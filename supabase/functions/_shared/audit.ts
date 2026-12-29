import type { AuthContext } from './supabase.ts'

export async function writeAudit(context: AuthContext, action: string, entityType: string, entityId: string | null): Promise<void> {
  const { error } = await context.db.from('audit_logs').insert({
    actor_user_id: context.user.id,
    actor_role: context.role,
    action,
    entity_type: entityType,
    entity_id: entityId,
  })
  if (error) throw new Error('Audit record could not be written')
}
