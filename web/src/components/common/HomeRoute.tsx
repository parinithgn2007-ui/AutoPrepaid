import { Navigate } from 'react-router-dom'
import { useAuth } from '../../auth/useAuth'
import { ConfigurationState, LoadingState } from './StateViews'

export function HomeRoute() {
  const { user, role, loading, configurationError } = useAuth()
  if (loading) return <LoadingState />
  if (configurationError) return <ConfigurationState message={configurationError} />
  if (user && role) return <Navigate to={`/${role}`} replace />
  return <Navigate to="/login" replace />
}
