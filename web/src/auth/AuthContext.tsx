import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react'
import type { Session } from '@supabase/supabase-js'
import { supabase, supabaseConfigurationError } from '../lib/supabase'
import { roleNames, type RoleKey } from '../types/navigation'
import type { AuthState, Profile } from '../types/auth'
import { AuthContext } from './auth-context'

export function AuthProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<AuthState>({ user: null, role: null, profile: null, loading: Boolean(supabase), configurationError: supabaseConfigurationError })
  const [authError, setAuthError] = useState<string | null>(null)

  const loadIdentity = useCallback(async (session: Session | null) => {
    if (!session || !supabase) {
      setState({ user: session?.user ?? null, role: null, profile: null, loading: false, configurationError: supabaseConfigurationError })
      return
    }
    setState((current) => ({ ...current, user: session.user, loading: true }))
    const [profileResult, roleResult] = await Promise.all([
      supabase.from('profiles').select('id, display_name, account_status').eq('id', session.user.id).maybeSingle(),
      supabase.from('user_roles').select('role').eq('user_id', session.user.id).is('revoked_at', null),
    ])
    if (profileResult.error || roleResult.error) {
      setState({ user: session.user, role: null, profile: null, loading: false, configurationError: null })
      setAuthError('Unable to load your protected profile and role. Check database setup and access policies.')
      return
    }
    const profile = profileResult.data as Profile | null
    const roles = (roleResult.data ?? []).map((entry) => entry.role).filter((value): value is RoleKey => roleNames.includes(value as RoleKey))
    setState({ user: session.user, role: roles.length === 1 ? roles[0] : null, profile, loading: false, configurationError: null })
    if (!profile || roles.length !== 1) setAuthError('Your profile or a single active role is not available. Contact a system administrator.')
  }, [])

  useEffect(() => {
    if (!supabase) {
      return
    }
    let active = true
    void supabase.auth.getSession().then(({ data, error }) => {
      if (!active) return
      if (error) setAuthError(error.message)
      void loadIdentity(data.session)
    })
    const { data: listener } = supabase.auth.onAuthStateChange((_event, session) => { void loadIdentity(session) })
    return () => { active = false; listener.subscription.unsubscribe() }
  }, [loadIdentity])

  const signIn = useCallback(async (email: string, password: string) => {
    setAuthError(null)
    if (!supabase) { setAuthError(supabaseConfigurationError); return }
    const { data, error } = await supabase.auth.signInWithPassword({ email, password })
    if (error) { setAuthError(error.message); return }
    await loadIdentity(data.session)
  }, [loadIdentity])

  const signOut = useCallback(async () => {
    setAuthError(null)
    if (!supabase) return
    const { error } = await supabase.auth.signOut()
    if (error) setAuthError(error.message)
  }, [])

  const value = useMemo(() => ({ ...state, signIn, signOut, authError, clearAuthError: () => setAuthError(null) }), [state, signIn, signOut, authError])
  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>
}
