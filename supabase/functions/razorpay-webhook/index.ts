import { getServiceClient } from '../_shared/supabase.ts'
import { jsonResponse } from '../_shared/http.ts'
import { verifyHmacSha256 } from '../_shared/crypto.ts'

interface RazorpayPayload {
  event?: unknown
  payload?: { payment?: { entity?: {
    id?: unknown
    order_id?: unknown
    amount?: unknown
    currency?: unknown
  } } }
}

function rupeesToMinorUnits(value: unknown): bigint | null {
  const amount = typeof value === 'string' ? value : typeof value === 'number' && Number.isFinite(value) ? String(value) : ''
  const match = /^(0|[1-9]\d*)(?:\.(\d{1,2}))?$/.exec(amount)
  if (!match) return null
  return BigInt(match[1]) * 100n + BigInt((match[2] ?? '').padEnd(2, '0') || '0')
}

async function readBoundedBody(request: Request, maxBytes: number): Promise<Uint8Array | null> {
  const contentLength = Number(request.headers.get('content-length') ?? 0)
  if (contentLength > maxBytes) return null
  if (!request.body) return null
  const reader = request.body.getReader()
  const chunks: Uint8Array[] = []
  let total = 0
  while (true) {
    const { done, value } = await reader.read()
    if (done) break
    total += value.byteLength
    if (total > maxBytes) {
      await reader.cancel()
      return null
    }
    chunks.push(value)
  }
  const body = new Uint8Array(total)
  let offset = 0
  for (const chunk of chunks) {
    body.set(chunk, offset)
    offset += chunk.byteLength
  }
  return body
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') return jsonResponse(request, 405, { error: 'Method not allowed' })
  const secret = Deno.env.get('RAZORPAY_WEBHOOK_SECRET')
  if (!secret) return jsonResponse(request, 503, { error: 'Webhook verification is not configured' })
  const signature = request.headers.get('x-razorpay-signature') ?? ''
  const eventId = request.headers.get('x-razorpay-event-id') ?? ''
  if (!eventId || eventId.length > 200 || !signature) {
    return jsonResponse(request, 400, { error: 'Required webhook headers are missing' })
  }

  const rawBody = await readBoundedBody(request, 256_000)
  if (!rawBody || rawBody.byteLength === 0) {
    return jsonResponse(request, 413, { error: 'Webhook body size is invalid' })
  }
  if (!await verifyHmacSha256(secret, rawBody, signature)) {
    return jsonResponse(request, 401, { error: 'Webhook signature is invalid' })
  }

  let payload: RazorpayPayload
  try { payload = JSON.parse(new TextDecoder().decode(rawBody)) as RazorpayPayload }
  catch { return jsonResponse(request, 400, { error: 'Webhook payload is invalid JSON' }) }

  const event = typeof payload.event === 'string' ? payload.event : ''
  if (!['payment.captured', 'payment.failed'].includes(event)) {
    return jsonResponse(request, 200, { ok: true, ignored: true })
  }
  const entity = payload.payload?.payment?.entity
  const orderId = typeof entity?.order_id === 'string' ? entity.order_id : ''
  const paymentId = typeof entity?.id === 'string' ? entity.id : ''
  const amountMinor = entity?.amount
  if (!orderId || !paymentId || typeof amountMinor !== 'number' || !Number.isSafeInteger(amountMinor)
    || amountMinor < 0 || entity?.currency !== 'INR') {
    return jsonResponse(request, 400, { error: 'Payment event fields are invalid' })
  }

  try {
    const db = getServiceClient()
    const { data: attempt, error: attemptError } = await db.from('payment_attempts')
      .select('id,payment_id,provider_order_reference,ride_payments!inner(amount,currency)')
      .eq('provider_name', 'razorpay').eq('provider_order_reference', orderId)
      .order('requested_at', { ascending: false }).limit(1).maybeSingle()
    if (attemptError) throw new Error('Payment lookup failed')
    if (!attempt) {
      const { data, error } = await db.rpc('apply_razorpay_webhook_event', {
        p_event_id: eventId,
        p_order_reference: orderId,
        p_payment_reference: paymentId,
        p_result: event === 'payment.captured' ? 'succeeded' : 'failed',
        p_failure_code: event === 'payment.failed' ? 'provider_payment_failed' : null,
      })
      if (error) throw new Error('Unmatched event persistence failed')
      return jsonResponse(request, 200, { ok: true, result: data })
    }
    const paymentRow = Array.isArray(attempt.ride_payments) ? attempt.ride_payments[0] : attempt.ride_payments
    if (!paymentRow || paymentRow.currency !== 'INR' || rupeesToMinorUnits(paymentRow.amount) !== BigInt(amountMinor)) {
      console.error('PS-5 Razorpay event amount/currency mismatch', { eventId })
      const { error: persistError } = await db.from('razorpay_webhook_events').upsert({
        provider_event_id: eventId,
        provider_order_reference: orderId,
        provider_payment_reference: paymentId,
        result: event === 'payment.captured' ? 'succeeded' : 'failed',
        processing_result: 'unmatched',
        processed_at: new Date().toISOString(),
      }, { onConflict: 'provider_event_id', ignoreDuplicates: true })
      if (persistError) throw new Error('Mismatched event persistence failed')
      return jsonResponse(request, 200, { ok: true, result: 'unmatched' })
    }
    const { data, error } = await db.rpc('apply_razorpay_webhook_event', {
      p_event_id: eventId,
      p_order_reference: orderId,
      p_payment_reference: paymentId,
      p_result: event === 'payment.captured' ? 'succeeded' : 'failed',
      p_failure_code: event === 'payment.failed' ? 'provider_payment_failed' : null,
    })
    if (error) throw new Error('Webhook state transition failed')
    return jsonResponse(request, 200, { ok: true, result: data })
  } catch (error) {
    console.error('PS-5 Razorpay webhook processing failed', {
      error: error instanceof Error ? error.message.slice(0, 100) : 'unknown',
      eventId,
    })
    return jsonResponse(request, 503, { error: 'Webhook event could not be processed' })
  }
})
