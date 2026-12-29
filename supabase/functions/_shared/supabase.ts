import { createClient, type SupabaseClient, type User } from 'npm:@supabase/supabase-js@2'

export type AppRole = 'admin' | 'police' | 'driver' | 'passenger'
export interface AuthContext {
  user: User
  role: AppRole
  db: SupabaseClient
}

let serviceClient: SupabaseClient | null = null

export function getServiceClient(): SupabaseClient {
  if (serviceClient) return serviceClient
  const url = Deno.env.get('SUPABASE_URL')?.trim()
  let serviceKey = ''
  const secretKeysJson = Deno.env.get('SUPABASE_SECRET_KEYS')
  if (secretKeysJson) {
    try {
      const secretKeys: unknown = JSON.parse(secretKeysJson)
      if (secretKeys && typeof secretKeys === 'object' && 'default' in secretKeys
        && typeof secretKeys.default === 'string') serviceKey = secretKeys.default.trim()
    } catch {
      throw new Error('Server Supabase secret-key configuration is invalid')
    }
  }
  // Compatibility for projects that have not moved from the legacy injected key yet.
  if (!serviceKey) serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')?.trim() ?? ''
  if (!url || !serviceKey) throw new Error('Server Supabase configuration is incomplete')
  serviceClient = createClient(url, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
  return serviceClient
}

export async function authenticateRequest(request: Request): Promise<AuthContext> {
  const authorization = request.headers.get('authorization') ?? ''
  const match = /^Bearer\s+(.+)$/i.exec(authorization)
  if (!match) throw new AuthError('A valid bearer session is required', 401)

  const db = getServiceClient()
  const { data, error } = await db.auth.getUser(match[1])
  if (error || !data.user) throw new AuthError('The Supabase session is invalid or expired', 401)

  const [{ data: roleRow, error: roleError }, { data: profile, error: profileError }] = await Promise.all([
    db.from('user_roles').select('role').eq('user_id', data.user.id).is('revoked_at', null).maybeSingle(),
    db.from('profiles').select('account_status').eq('id', data.user.id).maybeSingle(),
  ])
  if (roleError || profileError) throw new AuthError('Protected account access is unavailable', 503)
  if (!roleRow || !isRole(roleRow.role) || profile?.account_status !== 'active') {
    throw new AuthError('An active profile and one active database role are required', 403)
  }
  return { user: data.user, role: roleRow.role, db }
}

export function isRole(value: unknown): value is AppRole {
  return value === 'admin' || value === 'police' || value === 'driver' || value === 'passenger'
}

export function requireRole(context: AuthContext, allowed: readonly AppRole[]): void {
  if (!allowed.includes(context.role)) throw new AuthError('This operation is not allowed for the active role', 403)
}

export class AuthError extends Error {
  public readonly status: number

  constructor(message: string, status: number) {
    super(message)
    this.status = status
    this.name = 'AuthError'
  }
}
