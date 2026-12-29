import type { AuthContext } from './supabase.ts'
import { AuthError } from './supabase.ts'

interface RateLimitRule { limit: number; window_seconds: number }

export async function enforceRateLimit(context: AuthContext, operation: string): Promise<void> {
  const raw = Deno.env.get('PS5_RATE_LIMITS_JSON')
  if (!raw) throw new AuthError('Rate limits are not configured; this operation is disabled', 503)
  let rules: Record<string, RateLimitRule>
  try { rules = JSON.parse(raw) as Record<string, RateLimitRule> }
  catch { throw new AuthError('Rate-limit configuration is invalid', 503) }
  const rule = rules[operation]
  if (!rule || !Number.isInteger(rule.limit) || !Number.isInteger(rule.window_seconds)
    || rule.limit < 1 || rule.window_seconds < 1) {
    throw new AuthError(`Rate limit for ${operation} is not configured`, 503)
  }
  const { data, error } = await context.db.rpc('consume_ps5_rate_limit', {
    p_actor_user_id: context.user.id,
    p_operation: operation,
    p_limit: rule.limit,
    p_window_seconds: rule.window_seconds,
  })
  if (error) throw new AuthError('Rate-limit service is unavailable', 503)
  if (data !== true) throw new AuthError('Too many requests; retry later', 429)
}
