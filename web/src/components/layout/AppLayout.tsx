import { useState } from 'react'
import { Outlet } from 'react-router-dom'
import { Sidebar } from './Sidebar'
import { Topbar } from './Topbar'

export function AppLayout() {
  const [menuOpen, setMenuOpen] = useState(false)
  return <div className="app-shell"><Sidebar open={menuOpen} onNavigate={() => setMenuOpen(false)} /><div className="workspace"><Topbar onMenuClick={() => setMenuOpen((open) => !open)} /><main className="main-content"><Outlet /></main></div>{menuOpen && <button className="mobile-scrim" aria-label="Close navigation" onClick={() => setMenuOpen(false)} />}</div>
}
