export function LoadingState({ label = 'Checking your session…' }: { label?: string }) {
  return <main className="state-page"><div className="state-card"><span className="state-spinner" /><h1>{label}</h1><p>Please wait while the application checks your access.</p></div></main>
}

export function ConfigurationState({ message }: { message: string }) {
  return <main className="state-page"><div className="state-card"><div className="state-icon">!</div><p className="eyebrow">Configuration required</p><h1>Connect the Supabase project</h1><p>{message}</p><p className="state-note">Development preview pages remain available separately. They do not represent authentication or authorization.</p></div></main>
}

export function AccessDenied() {
  return <main className="state-page"><div className="state-card"><div className="state-icon">×</div><p className="eyebrow">Access denied</p><h1>This workspace is not assigned to your role</h1><p>Your verified account role does not allow access to this route.</p></div></main>
}
