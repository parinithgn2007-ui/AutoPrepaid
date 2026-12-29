import { AuthError } from './supabase.ts'
export { AuthError } from './supabase.ts'

export function corsHeaders(request: Request): HeadersInit {
  const origin = request.headers.get('origin')
  const configured = Deno.env.get('PS5_ALLOWED_ORIGINS')?.split(',').map((value) => value.trim()).filter(Boolean) ?? []
  const allowedOrigin = origin && configured.includes(origin) ? origin : ''
  return {
    ...(allowedOrigin ? { 'Access-Control-Allow-Origin': allowedOrigin, Vary: 'Origin' } : {}),
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info, x-razorpay-signature, x-razorpay-event-id, x-ps5-worker-secret',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  }
}

export function jsonResponse(request: Request, status: number, payload: unknown): Response {
  return new Response(JSON.stringify(payload), { status, headers: corsHeaders(request) })
}

export function serve(handler: (request: Request) => Promise<Response>): void {
  Deno.serve(async (request) => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) })
    if (request.method !== 'POST') return jsonResponse(request, 405, { error: 'Method not allowed' })
    const origin = request.headers.get('origin')
    const allowed = Deno.env.get('PS5_ALLOWED_ORIGINS')?.split(',').map((value) => value.trim()).filter(Boolean) ?? []
    if (origin && !allowed.includes(origin)) return jsonResponse(request, 403, { error: 'Origin is not configured' })
    try {
      return await handler(request)
    } catch (error) {
      if (error instanceof AuthError) return jsonResponse(request, error.status, { error: error.message })
      const message = error instanceof Error ? error.message : 'Unknown server error'
      console.error('PS-5 function request failed', { functionError: message.slice(0, 180) })
      return jsonResponse(request, 500, { error: 'The operation could not be completed' })
    }
  })
}

export async function readJson<T>(request: Request, maxBytes = 32_768): Promise<T> {
  const length = Number(request.headers.get('content-length') ?? 0)
  if (length > maxBytes) throw new AuthError('Request body is too large', 413)
  const text = await request.text()
  if (new TextEncoder().encode(text).byteLength > maxBytes) throw new AuthError('Request body is too large', 413)
  try {
    return JSON.parse(text) as T
  } catch {
    throw new AuthError('Request body must be valid JSON', 400)
  }
}

export function requiredString(value: unknown, name: string, maxLength = 200): string {
  if (typeof value !== 'string' || !value.trim() || value.length > maxLength) {
    throw new AuthError(`${name} is invalid`, 400)
  }
  return value.trim()
}

export function requiredUuid(value: unknown, name: string): string {
  const text = requiredString(value, name, 36)
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(text)) {
    throw new AuthError(`${name} is invalid`, 400)
  }
  return text
}

export function safeRpcError(error: unknown): never {
  const message = error instanceof Error ? error.message : ''
  if (/active .* role|not found|not eligible|not reviewable|must be|cannot|allowed only|invalid|expired|no active approved/i.test(message)) {
    throw new AuthError(message.slice(0, 240), 409)
  }
  throw new AuthError('The requested state change could not be completed', 409)
}
