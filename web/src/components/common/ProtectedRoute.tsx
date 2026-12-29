import { Navigate, Outlet, useLocation } from 'react-router-dom'
import type { RoleKey } from '../../types/navigation'
import { useAuth } from '../../auth/useAuth'
import { AccessDenied, ConfigurationState, LoadingState } from './StateViews'

export function ProtectedRoute({ allowedRoles }: { allowedRoles?: RoleKey[] }) {
  const { user, role, loading, configurationError, authError } = useAuth()
  const location = useLocation()
  if (loading) return <LoadingState />
  if (configurationError) return <ConfigurationState message={configurationError} />
  if (!user) return <Navigate to="/login" state={{ from: location.pathname }} replace />
  if (authError || !role) return <AccessDenied />
  if (allowedRoles && !allowedRoles.includes(role)) return <AccessDenied />
  return <Outlet />
}
