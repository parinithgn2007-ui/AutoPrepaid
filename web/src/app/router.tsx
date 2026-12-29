import { createBrowserRouter, Navigate } from 'react-router-dom'
import { AppLayout } from '../components/layout/AppLayout'
import { RoleOverview, SectionPlaceholder } from '../components/common/RolePlaceholder'
import { roleConfig, roleNames } from '../types/navigation'
import { ProtectedRoute } from '../components/common/ProtectedRoute'
import { LoginPage } from '../pages/LoginPage'
import { PreviewPage } from '../pages/PreviewPage'
import { HomeRoute } from '../components/common/HomeRoute'

const routes = roleNames.flatMap((role) => roleConfig[role].items.map((item, index) => ({
  path: `/${role}${item.path ? `/${item.path}` : ''}`,
  element: index === 0 ? <RoleOverview role={role} /> : <SectionPlaceholder />,
})))

export const router = createBrowserRouter([
  { path: '/', element: <HomeRoute /> },
  { path: '/login', element: <LoginPage /> },
  { path: '/preview/:role', element: <AppLayout />, children: [{ index: true, element: <PreviewPage /> }, { path: ':section', element: <PreviewPage /> }] },
  { element: <ProtectedRoute />, children: [{ element: <AppLayout />, children: routes }] },
  { path: '*', element: <Navigate to="/preview/passenger" replace /> },
])
