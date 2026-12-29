import { AuthError } from './supabase.ts'

export interface Coordinates { latitude: number; longitude: number }
export interface TrustedRoute { distanceKm: string; provider: string; reference: string | null }

export async function getTrustedRoadRoute(origin: Coordinates, destination: Coordinates): Promise<TrustedRoute> {
  const endpoint = Deno.env.get('PS5_ROUTING_ENDPOINT')?.trim()
  const apiKey = Deno.env.get('PS5_ROUTING_API_KEY')?.trim()
  const provider = Deno.env.get('PS5_ROUTING_PROVIDER_NAME')?.trim()
  if (!endpoint || !apiKey || !provider) {
    throw new AuthError('Trusted routing is not configured; retry when the routing service is available', 503)
  }
  let url: URL
  try { url = new URL(endpoint) }
  catch { throw new AuthError('Trusted routing configuration is invalid', 503) }
  if (url.protocol !== 'https:' && url.hostname !== 'localhost') {
    throw new AuthError('Trusted routing must use HTTPS', 503)
  }
  let response: Response
  try {
    response = await fetch(url, {
      method: 'POST',
      headers: { Authorization: `Bearer ${apiKey}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ origin, destination, units: 'meters', route: 'road' }),
      signal: AbortSignal.timeout(12_000),
    })
  } catch {
    throw new AuthError('Trusted routing is temporarily unavailable; retry the booking', 503)
  }
  if (!response.ok) throw new AuthError('Trusted routing is temporarily unavailable; retry the booking', 503)
  let payload: unknown
  try { payload = await response.json() }
  catch { throw new AuthError('Trusted routing returned an invalid response; retry the booking', 503) }
  if (!payload || typeof payload !== 'object') throw new AuthError('Trusted routing returned an invalid response', 503)
  const result = payload as { distanceMeters?: unknown; routeId?: unknown }
  if (typeof result.distanceMeters !== 'number' || !Number.isSafeInteger(result.distanceMeters) || result.distanceMeters <= 0) {
    throw new AuthError('Trusted routing returned an invalid road distance; retry the booking', 503)
  }
  if (result.distanceMeters > 10_000) throw new AuthError('The road route exceeds the 10 km limit', 422)
  return {
    distanceKm: (result.distanceMeters / 1000).toFixed(3),
    provider,
    reference: typeof result.routeId === 'string' ? result.routeId.slice(0, 200) : null,
  }
}
