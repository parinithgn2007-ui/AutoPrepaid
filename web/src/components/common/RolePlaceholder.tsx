import { useLocation } from 'react-router-dom'
import { roleConfig, type RoleKey } from '../../types/navigation'

export function RoleOverview({ role }: { role: RoleKey }) {
  const config = roleConfig[role]
  return <section className="page-content"><p className="eyebrow">{config.label} workspace</p><h1>{config.items[0].label}</h1><p className="page-description">A shared workspace for {config.label.toLowerCase()} services in Shivamogga.</p><div className="empty-state"><span className="empty-icon">○</span><h2>Workspace foundation</h2><p>This section is a placeholder. Operational workflows will be added in a later stage.</p></div></section>
}

export function SectionPlaceholder() {
  const location = useLocation()
  const segments = location.pathname.split('/')
  const role = (segments[1] === 'preview' ? segments[2] : segments[1] || 'passenger') as RoleKey
  const config = roleConfig[role] ?? roleConfig.passenger
  const item = config.items.find((entry) => `/${role}${entry.path ? `/${entry.path}` : ''}` === location.pathname)
  return <section className="page-content"><p className="eyebrow">{config.label} workspace</p><h1>{item?.label ?? 'Workspace'}</h1><p className="page-description">This area is reserved for {item?.label.toLowerCase() ?? 'workspace'} tools.</p><div className="empty-state"><span className="empty-icon">○</span><h2>Coming in a later stage</h2><p>No operational functionality is connected yet.</p></div></section>
}
