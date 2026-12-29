import { Navigate, useNavigate, useParams } from 'react-router-dom'
import { roleConfig, roleNames, type RoleKey } from '../types/navigation'
import { RoleOverview, SectionPlaceholder } from '../components/common/RolePlaceholder'

export function PreviewPage() {
  const { role: roleParam, section = '' } = useParams()
  const navigate = useNavigate()
  if (!roleParam || !roleNames.includes(roleParam as RoleKey)) return <Navigate to="/preview/passenger" replace />
  const role = roleParam as RoleKey
  const item = roleConfig[role].items.find((entry) => entry.path === section)
  if (section && !item) return <Navigate to={`/preview/${role}`} replace />
  return <><div className="preview-banner">Development preview · This view is not authenticated and grants no access to protected data.</div><div className="preview-role-picker"><label htmlFor="preview-role">Preview role</label><select id="preview-role" value={role} onChange={(event) => navigate(`/preview/${event.target.value}`)}>{roleNames.map((key) => <option key={key} value={key}>{roleConfig[key].shortLabel}</option>)}</select></div>{!section ? <RoleOverview role={role} /> : <SectionPlaceholder />}</>
}
