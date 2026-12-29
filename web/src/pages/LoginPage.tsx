import { useState, type FormEvent } from 'react'
import { Navigate, useLocation } from 'react-router-dom'
import { useAuth } from '../auth/useAuth'
import { ConfigurationState, LoadingState } from '../components/common/StateViews'

export function LoginPage() {
  const { user, loading, configurationError, signIn, authError } = useAuth()
  const location = useLocation()
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [submitting, setSubmitting] = useState(false)
  if (loading) return <LoadingState />
  if (configurationError) return <ConfigurationState message={configurationError} />
  if (user) return <Navigate to={(location.state as { from?: string } | null)?.from ?? '/'} replace />
  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSubmitting(true)
    await signIn(email, password)
    setSubmitting(false)
  }
  return <main className="state-page"><form className="login-card" onSubmit={handleSubmit}><div className="brand-mark">PS</div><p className="eyebrow">PS-5 Auto Management System</p><h1>Sign in</h1><p className="page-description">Use your authorized account to continue.</p>{authError && <p className="auth-error" role="alert">{authError}</p>}<label>Email<input type="email" autoComplete="username" required value={email} onChange={(event) => setEmail(event.target.value)} /></label><label>Password<input type="password" autoComplete="current-password" required value={password} onChange={(event) => setPassword(event.target.value)} /></label><button className="login-submit" disabled={submitting}>{submitting ? 'Signing in…' : 'Sign in'}</button><p className="state-note">Authentication is provided by Supabase. Contact an administrator if you need an account.</p></form></main>
}
