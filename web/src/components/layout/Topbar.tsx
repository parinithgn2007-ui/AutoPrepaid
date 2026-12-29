import { useLocation } from 'react-router-dom'
import { roleConfig, type RoleKey } from '../../types/navigation'
import { useAuth } from '../../auth/useAuth'

interface TopbarProps { onMenuClick: () => void }

export function Topbar({ onMenuClick }: TopbarProps) {
  const location = useLocation()
  const { user, role: verifiedRole, signOut } = useAuth()
  const preview = location.pathname.startsWith('/preview/')
  const activeRole = preview ? location.pathname.split('/')[2] as RoleKey : verifiedRole ?? 'passenger'
  const config = roleConfig[activeRole] ?? roleConfig.passenger
  const current = config.items.find((item) => `${preview ? '/preview' : ''}/${activeRole}${item.path ? `/${item.path}` : ''}` === location.pathname)
  return <header className="topbar"><button className="menu-toggle" onClick={onMenuClick} aria-label="Open navigation">☰</button><div className="breadcrumb"><span>Workspace</span><span className="crumb-separator">/</span><strong>{current?.label ?? 'Dashboard'}</strong></div><div className="topbar-actions">{preview ? <span className="preview-badge">Development preview</span> : user && <><span className="signed-in-label">{user.email}</span><button className="signout-button" onClick={() => void signOut()}>Sign out</button></>}<span className="topbar-divider" /><div className="profile-badge" aria-label={config.label}>{config.shortLabel.slice(0, 1)}</div></div></header>
}
