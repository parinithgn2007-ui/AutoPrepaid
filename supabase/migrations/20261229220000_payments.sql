-- PS-5 Migration 6: payment intents, provider attempts, cash collection,
-- dispute records, and immutable payment status history.
-- Provider verification and every sensitive write are trusted-backend only.

CREATE TABLE public.fare_records (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  ride_booking_id uuid NOT NULL UNIQUE REFERENCES public.ride_bookings (id) ON DELETE RESTRICT,
  fare_rule_id uuid NOT NULL REFERENCES public.fare_rules (id) ON DELETE RESTRICT,
  driver_id uuid REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  passenger_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  route_distance_km numeric NOT NULL CHECK (route_distance_km > 0 AND route_distance_km <= 10),
  ride_started_at timestamptz NOT NULL,
  timezone text NOT NULL CHECK (timezone = 'Asia/Kolkata'),
  policy_version integer NOT NULL CHECK (policy_version > 0),
  night_surcharge_applied boolean NOT NULL,
  base_amount_full_precision numeric NOT NULL CHECK (base_amount_full_precision >= 0),
  surcharge_percent numeric(5,2) NOT NULL CHECK (surcharge_percent IN (0.00, 30.00)),
  surcharge_amount_full_precision numeric NOT NULL CHECK (surcharge_amount_full_precision >= 0),
  amount numeric(12,2) NOT NULL CHECK (amount >= 0),
  currency char(3) NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  calculation_snapshot jsonb NOT NULL,
  issued_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  idempotency_key uuid NOT NULL UNIQUE DEFAULT pg_catalog.gen_random_uuid(),
  CHECK ((night_surcharge_applied AND surcharge_percent = 30.00)
      OR (NOT night_surcharge_applied AND surcharge_percent = 0.00)),
  CHECK ((night_surcharge_applied AND surcharge_amount_full_precision >= 0)
      OR (NOT night_surcharge_applied AND surcharge_amount_full_precision = 0))
);
CREATE INDEX fare_records_passenger_time_idx ON public.fare_records (passenger_user_id, issued_at DESC);
CREATE INDEX fare_records_driver_time_idx ON public.fare_records (driver_id, issued_at DESC) WHERE driver_id IS NOT NULL;
CREATE INDEX fare_records_policy_version_idx ON public.fare_records (policy_version, issued_at DESC);

CREATE OR REPLACE FUNCTION public.capture_ps5_fare_record()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF OLD.status = 'confirmed' AND NEW.status = 'in_progress' THEN
    INSERT INTO public.fare_records (
      ride_booking_id, fare_rule_id, driver_id, vehicle_id, passenger_user_id,
      route_distance_km, ride_started_at, timezone, policy_version,
      night_surcharge_applied, base_amount_full_precision, surcharge_percent,
      surcharge_amount_full_precision, amount, calculation_snapshot
    ) VALUES (
      NEW.id, NEW.fare_rule_id, NEW.driver_id, NEW.vehicle_id, NEW.passenger_user_id,
      NEW.route_distance_km, NEW.ride_started_at, 'Asia/Kolkata', NEW.fare_policy_version,
      NEW.night_surcharge_applied, NEW.base_amount,
      CASE WHEN NEW.night_surcharge_applied THEN 30.00 ELSE 0.00 END,
      NEW.surcharge_amount, NEW.final_fare, NEW.fare_snapshot
    ) ON CONFLICT (ride_booking_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.capture_ps5_fare_record() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER ride_bookings_capture_fare_record
AFTER UPDATE OF status ON public.ride_bookings
FOR EACH ROW EXECUTE FUNCTION public.capture_ps5_fare_record();

CREATE TABLE public.ride_payments (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  ride_booking_id uuid NOT NULL REFERENCES public.ride_bookings (id) ON DELETE RESTRICT,
  fare_record_id uuid REFERENCES public.fare_records (id) ON DELETE RESTRICT,
  payer_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  method text NOT NULL CHECK (method IN ('upi', 'cash')),
  amount numeric(12,2) NOT NULL CHECK (amount >= 0),
  currency char(3) NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN (
    'pending', 'succeeded', 'failed', 'refund_review', 'cash_due',
    'cash_collected', 'disputed', 'corrected')),
  provider_name text,
  provider_order_reference text,
  provider_payment_reference text,
  idempotency_key uuid NOT NULL UNIQUE,
  succeeded_at timestamptz,
  collected_at timestamptz,
  collected_by_driver_id uuid REFERENCES public.drivers (id) ON DELETE RESTRICT,
  refund_reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK ((method = 'upi' AND provider_name = 'razorpay') OR method = 'cash'),
  CHECK ((collected_at IS NULL) = (collected_by_driver_id IS NULL)),
  CHECK (status <> 'succeeded' OR (method = 'upi' AND succeeded_at IS NOT NULL)),
  CHECK (status <> 'cash_collected' OR (method = 'cash' AND collected_at IS NOT NULL)),
  CHECK (status NOT IN ('cash_due', 'cash_collected', 'disputed', 'corrected') OR method = 'cash')
);
CREATE UNIQUE INDEX ride_payments_provider_order_uidx
  ON public.ride_payments (provider_name, provider_order_reference)
  WHERE provider_order_reference IS NOT NULL;
CREATE UNIQUE INDEX ride_payments_provider_payment_uidx
  ON public.ride_payments (provider_name, provider_payment_reference)
  WHERE provider_payment_reference IS NOT NULL;
CREATE INDEX ride_payments_booking_time_idx ON public.ride_payments (ride_booking_id, created_at DESC);
CREATE INDEX ride_payments_payer_time_idx ON public.ride_payments (payer_user_id, created_at DESC);
CREATE INDEX ride_payments_status_time_idx ON public.ride_payments (status, created_at DESC);

CREATE TABLE public.payment_attempts (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  payment_id uuid NOT NULL REFERENCES public.ride_payments (id) ON DELETE RESTRICT,
  attempt_number integer NOT NULL CHECK (attempt_number > 0),
  provider_name text NOT NULL CHECK (provider_name = 'razorpay'),
  provider_order_reference text,
  provider_payment_reference text,
  provider_event_id text,
  status text NOT NULL CHECK (status IN ('created', 'pending', 'succeeded', 'failed', 'duplicate', 'refund_review')),
  failure_code text,
  idempotency_key uuid NOT NULL UNIQUE,
  requested_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  resolved_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (payment_id, attempt_number)
);
CREATE UNIQUE INDEX payment_attempts_provider_event_uidx
  ON public.payment_attempts (provider_name, provider_event_id)
  WHERE provider_event_id IS NOT NULL;
CREATE UNIQUE INDEX payment_attempts_provider_payment_uidx
  ON public.payment_attempts (provider_name, provider_payment_reference)
  WHERE provider_payment_reference IS NOT NULL;
CREATE INDEX payment_attempts_payment_time_idx ON public.payment_attempts (payment_id, requested_at DESC);

CREATE TABLE public.payment_status_history (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  payment_id uuid NOT NULL REFERENCES public.ride_payments (id) ON DELETE RESTRICT,
  old_status text,
  new_status text NOT NULL,
  actor_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  source text NOT NULL CHECK (source IN ('backend', 'razorpay_webhook', 'driver_cash_collection', 'authorised_correction')),
  provider_event_id text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurred_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX payment_status_history_payment_time_idx
  ON public.payment_status_history (payment_id, occurred_at DESC);

CREATE TABLE public.payment_disputes (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  payment_id uuid NOT NULL REFERENCES public.ride_payments (id) ON DELETE RESTRICT,
  passenger_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  description text NOT NULL,
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'under_review', 'resolved', 'rejected')),
  resolution text,
  reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK ((reviewed_by IS NULL) = (reviewed_at IS NULL))
);
CREATE INDEX payment_disputes_passenger_time_idx ON public.payment_disputes (passenger_user_id, created_at DESC);
CREATE INDEX payment_disputes_status_time_idx ON public.payment_disputes (status, created_at DESC);

CREATE OR REPLACE FUNCTION public.require_successful_upi_before_confirmation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF OLD.status IS DISTINCT FROM 'confirmed' AND NEW.status = 'confirmed'
    AND EXISTS (SELECT 1 FROM public.ride_payments p
      WHERE p.ride_booking_id = NEW.id AND p.method = 'upi')
    AND NOT EXISTS (SELECT 1 FROM public.ride_payments p
      WHERE p.ride_booking_id = NEW.id AND p.method = 'upi' AND p.status = 'succeeded') THEN
    RAISE EXCEPTION 'UPI payment must be verified by trusted backend before ride confirmation';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.require_successful_upi_before_confirmation() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER ride_booking_require_upi_success
BEFORE UPDATE OF status ON public.ride_bookings
FOR EACH ROW EXECUTE FUNCTION public.require_successful_upi_before_confirmation();

CREATE TRIGGER ride_payments_set_updated_at BEFORE UPDATE ON public.ride_payments
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER payment_disputes_set_updated_at BEFORE UPDATE ON public.payment_disputes
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.record_cash_collection(
  p_payment_id uuid, p_driver_user_id uuid, p_amount numeric
)
RETURNS public.ride_payments
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_payment public.ride_payments%ROWTYPE;
  v_driver_id uuid;
BEGIN
  SELECT d.id INTO v_driver_id FROM public.drivers d
  JOIN public.user_roles ur ON ur.user_id = d.user_id AND ur.role = 'driver' AND ur.revoked_at IS NULL
  WHERE d.user_id = p_driver_user_id AND d.status = 'active';
  IF NOT FOUND THEN RAISE EXCEPTION 'Active assigned driver is required'; END IF;
  SELECT p.* INTO v_payment FROM public.ride_payments p
  JOIN public.ride_bookings b ON b.id = p.ride_booking_id
  WHERE p.id = p_payment_id AND p.method = 'cash' AND p.status = 'cash_due'
    AND p.amount = p_amount AND b.status = 'completed' AND b.driver_id = v_driver_id
  FOR UPDATE OF p;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cash due payment, completed ride, driver, or amount does not match'; END IF;
  UPDATE public.ride_payments SET status = 'cash_collected', collected_at = pg_catalog.now(),
    collected_by_driver_id = v_driver_id WHERE id = v_payment.id RETURNING * INTO v_payment;
  INSERT INTO public.payment_status_history (payment_id, old_status, new_status,
    actor_user_id, source, details)
  VALUES (v_payment.id, 'cash_due', 'cash_collected', p_driver_user_id,
    'driver_cash_collection', pg_catalog.jsonb_build_object('amount', p_amount, 'driver_id', v_driver_id));
  RETURN v_payment;
END;
$function$;
REVOKE ALL ON FUNCTION public.record_cash_collection(uuid, uuid, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_cash_collection(uuid, uuid, numeric) TO service_role;

ALTER TABLE public.ride_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fare_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_disputes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.fare_records, public.ride_payments, public.payment_attempts, public.payment_status_history,
  public.payment_disputes FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.fare_records, public.ride_payments, public.payment_status_history, public.payment_disputes TO authenticated;
GRANT INSERT (payment_id, passenger_user_id, description) ON public.payment_disputes TO authenticated;
GRANT SELECT, INSERT ON public.fare_records TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.ride_payments, public.payment_attempts,
  public.payment_disputes TO service_role;
GRANT SELECT, INSERT ON public.payment_status_history TO service_role;

CREATE POLICY fare_records_select_passenger ON public.fare_records
  FOR SELECT TO authenticated USING (
    public.has_active_role('passenger') AND passenger_user_id = (SELECT auth.uid()));
CREATE POLICY fare_records_select_assigned_driver ON public.fare_records
  FOR SELECT TO authenticated USING (
    public.has_active_role('driver') AND EXISTS (
      SELECT 1 FROM public.drivers d WHERE d.id = fare_records.driver_id AND d.user_id = (SELECT auth.uid())));
CREATE POLICY fare_records_select_admin_oversight ON public.fare_records
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));

CREATE POLICY ride_payments_select_passenger ON public.ride_payments
  FOR SELECT TO authenticated USING (
    public.has_active_role('passenger') AND payer_user_id = (SELECT auth.uid()));
CREATE POLICY ride_payments_select_assigned_driver ON public.ride_payments
  FOR SELECT TO authenticated USING (
    public.has_active_role('driver') AND EXISTS (
      SELECT 1 FROM public.ride_bookings b JOIN public.drivers d ON d.id = b.driver_id
      WHERE b.id = ride_payments.ride_booking_id AND d.user_id = (SELECT auth.uid())));
CREATE POLICY payment_history_select_participant ON public.payment_status_history
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.ride_payments p WHERE p.id = payment_status_history.payment_id
      AND p.payer_user_id = (SELECT auth.uid())));
CREATE POLICY payment_disputes_select_passenger ON public.payment_disputes
  FOR SELECT TO authenticated USING (
    public.has_active_role('passenger') AND passenger_user_id = (SELECT auth.uid()));
CREATE POLICY payment_disputes_insert_passenger ON public.payment_disputes
  FOR INSERT TO authenticated WITH CHECK (
    public.has_active_role('passenger') AND passenger_user_id = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.ride_payments p
      WHERE p.id = payment_disputes.payment_id AND p.payer_user_id = (SELECT auth.uid())));

COMMENT ON TABLE public.ride_payments IS
  'Payment collection is independent of booking confirmation. Razorpay success is backend/webhook-authoritative; cash collection is recorded after ride completion. The approved pre-confirmation UPI amount timing versus actual ride-start fare remains an integration decision.';
COMMENT ON TABLE public.payment_attempts IS
  'Razorpay attempts and webhook identifiers; provider secrets/signature verification remain exclusively in trusted Edge Function secrets and code.';
COMMENT ON TABLE public.payment_disputes IS
  'Passenger-visible cash/payment dispute intake. Corrections and resolutions are trusted audited operations; no automatic refund policy is defined.';
COMMENT ON TABLE public.fare_records IS
  'Immutable ride-start fare receipt snapshot. Created when trusted M5 logic transitions a booking from confirmed to in_progress; calculation and policy version are preserved.';
