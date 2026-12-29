import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'
import { enqueueInAppNotification } from './notifications.ts'

export async function dispatchNext(db: SupabaseClient, bookingId: string): Promise<{ offerId: string | null; status: string }> {
  const { data, error } = await db.rpc('offer_next_driver', { p_booking_id: bookingId })
  if (error) throw new Error('Driver dispatch could not be advanced')
  const offer = Array.isArray(data) ? data[0] : data
  if (!offer?.id || !offer.driver_id) {
    const { data: booking } = await db.from('ride_bookings').select('passenger_user_id,status').eq('id', bookingId).maybeSingle()
    if (booking?.passenger_user_id && booking.status === 'no_driver_available') {
      await enqueueInAppNotification(db, {
        userId: booking.passenger_user_id, dedupeKey: `ride-no-driver:${bookingId}`, type: 'ride_dispatch',
        title: 'No eligible driver is available yet', body: 'You can retry the request later.',
        entityType: 'ride_booking', entityId: bookingId,
      })
    }
    return { offerId: null, status: booking?.status ?? 'unknown' }
  }
  const { data: driver } = await db.from('drivers').select('user_id').eq('id', offer.driver_id).maybeSingle()
  if (driver?.user_id) {
    await enqueueInAppNotification(db, {
      userId: driver.user_id, dedupeKey: `ride-offer:${offer.id}`, type: 'ride_offer',
      title: 'A ride request is available', entityType: 'ride_booking', entityId: bookingId,
    })
  }
  return { offerId: offer.id, status: 'offering' }
}
