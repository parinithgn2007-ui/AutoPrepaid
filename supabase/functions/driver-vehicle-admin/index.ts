import { authenticateRequest, requireRole, AuthError } from '../_shared/supabase.ts'
import { jsonResponse, readJson, requiredString, requiredUuid, safeRpcError, serve } from '../_shared/http.ts'
import { enforceRateLimit } from '../_shared/rate-limit.ts'

interface Body {
  action?: unknown
  driverId?: unknown
  vehicleId?: unknown
  documentId?: unknown
  decision?: unknown
  remarks?: unknown
  reason?: unknown
  online?: unknown
  latitude?: unknown
  longitude?: unknown
}

function optionalText(value: unknown, max = 1000): string | null {
  if (value === undefined || value === null || value === '') return null
  if (typeof value !== 'string' || value.length > max) throw new AuthError('Text field is invalid', 400)
  return value.trim()
}

function coordinate(value: unknown, min: number, max: number): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) {
    throw new AuthError('Coordinate is invalid', 400)
  }
  return value
}

serve(async (request) => {
  const context = await authenticateRequest(request)
  const body = await readJson<Body>(request)
  const action = requiredString(body.action, 'action', 50)
  const id = context.user.id
  let result: { data: unknown; error: unknown }

  switch (action) {
    case 'police_review_driver':
      requireRole(context, ['police'])
      await enforceRateLimit(context, 'driver_review')
      result = await context.db.rpc('police_record_driver_review', {
        p_officer_user_id: id, p_driver_id: requiredUuid(body.driverId, 'driverId'),
        p_remarks: optionalText(body.remarks),
      })
      break
    case 'police_review_vehicle':
      requireRole(context, ['police'])
      await enforceRateLimit(context, 'vehicle_review')
      result = await context.db.rpc('police_record_vehicle_review', {
        p_officer_user_id: id, p_vehicle_id: requiredUuid(body.vehicleId, 'vehicleId'),
        p_remarks: optionalText(body.remarks),
      })
      break
    case 'admin_verify_driver':
      requireRole(context, ['admin'])
      await enforceRateLimit(context, 'admin_verification')
      result = await context.db.rpc('admin_review_driver', {
        p_admin_user_id: id, p_driver_id: requiredUuid(body.driverId, 'driverId'),
        p_decision: requiredString(body.decision, 'decision', 16), p_remarks: optionalText(body.remarks),
      })
      break
    case 'admin_verify_vehicle':
      requireRole(context, ['admin'])
      await enforceRateLimit(context, 'admin_verification')
      result = await context.db.rpc('admin_review_vehicle', {
        p_admin_user_id: id, p_vehicle_id: requiredUuid(body.vehicleId, 'vehicleId'),
        p_decision: requiredString(body.decision, 'decision', 16), p_remarks: optionalText(body.remarks),
      })
      break
    case 'admin_review_driver_document':
      requireRole(context, ['admin'])
      await enforceRateLimit(context, 'admin_verification')
      result = await context.db.rpc('admin_review_driver_document', {
        p_admin_user_id: id, p_document_id: requiredUuid(body.documentId, 'documentId'),
        p_decision: requiredString(body.decision, 'decision', 16), p_reason: optionalText(body.reason),
      })
      break
    case 'admin_review_vehicle_document':
      requireRole(context, ['admin'])
      await enforceRateLimit(context, 'admin_verification')
      result = await context.db.rpc('admin_review_vehicle_document', {
        p_admin_user_id: id, p_document_id: requiredUuid(body.documentId, 'documentId'),
        p_decision: requiredString(body.decision, 'decision', 16), p_reason: optionalText(body.reason),
      })
      break
    case 'admin_assign_vehicle':
      requireRole(context, ['admin'])
      await enforceRateLimit(context, 'vehicle_assignment')
      result = await context.db.rpc('admin_assign_vehicle', {
        p_admin_user_id: id, p_driver_id: requiredUuid(body.driverId, 'driverId'),
        p_vehicle_id: requiredUuid(body.vehicleId, 'vehicleId'),
      })
      break
    case 'driver_presence':
      requireRole(context, ['driver'])
      await enforceRateLimit(context, 'driver_presence')
      if (typeof body.online !== 'boolean') throw new AuthError('online must be a boolean', 400)
      result = await context.db.rpc('set_driver_presence', {
        p_driver_user_id: id,
        p_is_online: body.online,
        p_latitude: body.online ? coordinate(body.latitude, -90, 90) : null,
        p_longitude: body.online ? coordinate(body.longitude, -180, 180) : null,
      })
      break
    default:
      return jsonResponse(request, 400, { error: 'Unsupported operation' })
  }
  if (result.error) safeRpcError(result.error)
  return jsonResponse(request, 200, { ok: true, result: result.data })
})
