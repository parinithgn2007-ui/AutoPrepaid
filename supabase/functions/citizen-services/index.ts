import { authenticateRequest, requireRole } from '../_shared/supabase.ts'
import { AuthError, jsonResponse, readJson, requiredString, requiredUuid, serve } from '../_shared/http.ts'
import { enforceRateLimit } from '../_shared/rate-limit.ts'

interface Body {
  action?: unknown
  category?: unknown
  subject?: unknown
  description?: unknown
  bookingId?: unknown
  fareRecordId?: unknown
  reportType?: unknown
  latitude?: unknown
  longitude?: unknown
}

function optionalCoordinate(value: unknown, min: number, max: number, name: string): number | null {
  if (value === undefined || value === null) return null
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) {
    throw new AuthError(`${name} is invalid`, 400)
  }
  return value
}

serve(async (request) => {
  const context = await authenticateRequest(request)
  const body = await readJson<Body>(request)
  const action = requiredString(body.action, 'action', 32)

  if (action === 'submit_grievance') {
    requireRole(context, ['passenger'])
    await enforceRateLimit(context, 'grievance_submit')
    const category = requiredString(body.category, 'category', 40)
    if (!['driver_behaviour', 'overcharging', 'unsafe_driving', 'refusal', 'permit_qr_issue', 'other'].includes(category)) {
      throw new AuthError('category is unsupported', 400)
    }
    const subject = requiredString(body.subject, 'subject', 200)
    const description = requiredString(body.description, 'description', 5000)
    const bookingId = body.bookingId === undefined ? null : requiredUuid(body.bookingId, 'bookingId')
    const fareRecordId = body.fareRecordId === undefined ? null : requiredUuid(body.fareRecordId, 'fareRecordId')

    if (bookingId) {
      const { data, error } = await context.db.from('ride_bookings').select('id,driver_id')
        .eq('id', bookingId).eq('passenger_user_id', context.user.id).maybeSingle()
      if (error || !data) throw new AuthError('Related booking is not available to this passenger', 404)
    }
    if (fareRecordId) {
      const { data, error } = await context.db.from('fare_records').select('id,ride_booking_id')
        .eq('id', fareRecordId).eq('passenger_user_id', context.user.id).maybeSingle()
      if (error || !data || (bookingId && data.ride_booking_id !== bookingId)) {
        throw new AuthError('Related fare record is not available to this passenger', 404)
      }
    }
    const { data, error } = await context.db.from('grievances').insert({
      submitter_user_id: context.user.id,
      category,
      subject,
      description,
      ride_booking_id: bookingId,
      fare_record_id: fareRecordId,
    }).select('id,reference_number,status').single()
    if (error || !data) throw new AuthError('Grievance could not be recorded', 409)
    return jsonResponse(request, 201, { ok: true, ...data })
  }

  if (action === 'report_emergency') {
    requireRole(context, ['passenger', 'driver'])
    await enforceRateLimit(context, 'emergency_report')
    const reportType = requiredString(body.reportType, 'reportType', 80)
    const description = body.description === undefined ? null : requiredString(body.description, 'description', 3000)
    const bookingId = body.bookingId === undefined ? null : requiredUuid(body.bookingId, 'bookingId')
    const latitude = optionalCoordinate(body.latitude, -90, 90, 'latitude')
    const longitude = optionalCoordinate(body.longitude, -180, 180, 'longitude')
    if ((latitude === null) !== (longitude === null)) throw new AuthError('Both coordinates must be provided together', 400)

    if (bookingId) {
      let query = context.db.from('ride_bookings').select('id,passenger_user_id,driver_id')
        .eq('id', bookingId)
      if (context.role === 'passenger') query = query.eq('passenger_user_id', context.user.id)
      const { data, error } = await query.maybeSingle()
      if (error || !data) throw new AuthError('Related booking is not available to this account', 404)
      if (context.role === 'driver') {
        const { data: driver } = await context.db.from('drivers').select('id').eq('user_id', context.user.id).maybeSingle()
        if (!driver || driver.id !== data.driver_id) throw new AuthError('Related booking is not available to this driver', 404)
      }
    }
    const { data, error } = await context.db.from('emergency_reports').insert({
      reporter_user_id: context.user.id,
      ride_booking_id: bookingId,
      report_type: reportType,
      description,
      latitude,
      longitude,
    }).select('id,reference_number,status,created_at').single()
    if (error || !data) throw new AuthError('Emergency report could not be recorded', 409)
    return jsonResponse(request, 201, { ok: true, ...data, responseGuarantee: 'none_configured' })
  }

  return jsonResponse(request, 400, { error: 'Unsupported operation' })
})
