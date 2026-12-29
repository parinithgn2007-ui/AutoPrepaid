import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'

export async function enqueueInAppNotification(
  db: SupabaseClient,
  input: { userId: string; dedupeKey: string; type: string; title: string; body?: string; entityType?: string; entityId?: string },
): Promise<void> {
  const { data, error } = await db.from('notifications').upsert({
    user_id: input.userId,
    deduplication_key: input.dedupeKey,
    notification_type: input.type,
    title: input.title,
    body: input.body ?? null,
    entity_type: input.entityType ?? null,
    entity_id: input.entityId ?? null,
  }, { onConflict: 'user_id,deduplication_key', ignoreDuplicates: true }).select('id').maybeSingle()
  if (error) throw new Error('Notification persistence failed')
  if (data?.id) {
    const now = new Date().toISOString()
    const { error: deliveryError } = await db.from('notification_deliveries').upsert({
      notification_id: data.id,
      channel: 'in_app',
      status: 'delivered',
      attempt_count: 1,
      attempted_at: now,
      delivered_at: now,
    }, { onConflict: 'notification_id,channel', ignoreDuplicates: true })
    if (deliveryError) throw new Error('In-app delivery record could not be saved')
  }
}
