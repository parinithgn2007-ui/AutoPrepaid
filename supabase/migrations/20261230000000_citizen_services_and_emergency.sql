-- PS-5 Migration 8: passenger complaints, complaint evidence, emergency
-- reports, in-app notifications, and asynchronous delivery state.

CREATE TABLE public.grievances (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  reference_number text NOT NULL UNIQUE DEFAULT
    ('PS5-' || pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 12))),
  submitter_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  category text NOT NULL CHECK (category IN ('driver_behaviour', 'overcharging', 'unsafe_driving', 'refusal', 'permit_qr_issue', 'other')),
  subject text NOT NULL CHECK (pg_catalog.btrim(subject) <> ''),
  description text NOT NULL CHECK (pg_catalog.btrim(description) <> ''),
  fare_record_id uuid REFERENCES public.fare_records (id) ON DELETE SET NULL,
  ride_booking_id uuid REFERENCES public.ride_bookings (id) ON DELETE SET NULL,
  related_driver_id uuid REFERENCES public.drivers (id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'submitted'
    CHECK (status IN ('submitted', 'under_review', 'action_required', 'resolved', 'rejected')),
  assigned_to uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  assigned_at timestamptz,
  resolved_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK ((assigned_to IS NULL) = (assigned_at IS NULL)),
  CHECK ((status IN ('resolved', 'rejected')) = (resolved_at IS NOT NULL))
);
CREATE INDEX grievances_submitter_time_idx ON public.grievances (submitter_user_id, created_at DESC);
CREATE INDEX grievances_status_time_idx ON public.grievances (status, created_at DESC);
CREATE INDEX grievances_assignee_status_idx ON public.grievances (assigned_to, status) WHERE assigned_to IS NOT NULL;
CREATE INDEX grievances_ride_idx ON public.grievances (ride_booking_id) WHERE ride_booking_id IS NOT NULL;

CREATE TABLE public.grievance_updates (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  grievance_id uuid NOT NULL REFERENCES public.grievances (id) ON DELETE RESTRICT,
  author_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  update_type text NOT NULL CHECK (update_type IN ('comment', 'status_change', 'assignment', 'system')),
  body text,
  old_status text,
  new_status text CHECK (new_status IS NULL OR new_status IN ('submitted', 'under_review', 'action_required', 'resolved', 'rejected')),
  visibility text NOT NULL DEFAULT 'public_to_participants'
    CHECK (visibility IN ('public_to_participants', 'staff_only')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX grievance_updates_case_time_idx ON public.grievance_updates (grievance_id, created_at);

CREATE TABLE public.grievance_evidence (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  grievance_id uuid NOT NULL REFERENCES public.grievances (id) ON DELETE RESTRICT,
  submitted_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  storage_bucket text NOT NULL DEFAULT 'complaint-evidence' CHECK (storage_bucket = 'complaint-evidence'),
  storage_path text NOT NULL CHECK (pg_catalog.btrim(storage_path) <> ''),
  media_type text,
  byte_size bigint CHECK (byte_size IS NULL OR byte_size > 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (storage_bucket, storage_path)
);
CREATE INDEX grievance_evidence_case_idx ON public.grievance_evidence (grievance_id, created_at DESC);

CREATE TABLE public.emergency_reports (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  reference_number text NOT NULL UNIQUE DEFAULT
    ('PS5-E-' || pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 12))),
  reporter_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  ride_booking_id uuid REFERENCES public.ride_bookings (id) ON DELETE SET NULL,
  report_type text NOT NULL,
  description text,
  latitude numeric(9,6),
  longitude numeric(9,6),
  status text NOT NULL DEFAULT 'reported' CHECK (status IN ('reported', 'received', 'investigating', 'resolved')),
  assigned_responder_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  received_at timestamptz,
  resolved_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK ((latitude IS NULL) = (longitude IS NULL)),
  CHECK (latitude IS NULL OR latitude BETWEEN -90 AND 90),
  CHECK (longitude IS NULL OR longitude BETWEEN -180 AND 180),
  CHECK ((status IN ('received', 'investigating', 'resolved')) = (received_at IS NOT NULL)),
  CHECK ((status = 'resolved') = (resolved_at IS NOT NULL))
);
CREATE INDEX emergency_reports_reporter_time_idx ON public.emergency_reports (reporter_user_id, created_at DESC);
CREATE INDEX emergency_reports_status_time_idx ON public.emergency_reports (status, created_at DESC);
CREATE INDEX emergency_reports_responder_status_idx ON public.emergency_reports (assigned_responder_id, status);

CREATE TABLE public.emergency_report_evidence (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  emergency_report_id uuid NOT NULL REFERENCES public.emergency_reports (id) ON DELETE RESTRICT,
  submitted_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  storage_bucket text NOT NULL DEFAULT 'complaint-evidence' CHECK (storage_bucket = 'complaint-evidence'),
  storage_path text NOT NULL CHECK (pg_catalog.btrim(storage_path) <> ''),
  media_type text,
  byte_size bigint CHECK (byte_size IS NULL OR byte_size > 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (storage_bucket, storage_path)
);
CREATE INDEX emergency_evidence_report_idx ON public.emergency_report_evidence (emergency_report_id, created_at DESC);

CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  deduplication_key text NOT NULL,
  notification_type text NOT NULL,
  title text NOT NULL,
  body text,
  entity_type text,
  entity_id uuid,
  read_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (user_id, deduplication_key)
);
CREATE INDEX notifications_user_time_idx ON public.notifications (user_id, created_at DESC);
CREATE INDEX notifications_unread_idx ON public.notifications (user_id, created_at DESC) WHERE read_at IS NULL;

CREATE TABLE public.notification_deliveries (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  notification_id uuid NOT NULL REFERENCES public.notifications (id) ON DELETE CASCADE,
  channel text NOT NULL CHECK (channel IN ('in_app', 'push', 'email', 'sms')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'delivered', 'failed', 'skipped')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  provider_name text,
  provider_reference text,
  last_error_code text,
  next_attempt_at timestamptz,
  attempted_at timestamptz,
  delivered_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (notification_id, channel)
);
CREATE INDEX notification_deliveries_retry_idx ON public.notification_deliveries (status, next_attempt_at)
  WHERE status IN ('pending', 'failed');

CREATE TRIGGER grievances_set_updated_at BEFORE UPDATE ON public.grievances
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER emergency_reports_set_updated_at BEFORE UPDATE ON public.emergency_reports
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER notification_deliveries_set_updated_at BEFORE UPDATE ON public.notification_deliveries
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

INSERT INTO storage.buckets (id, name, public)
VALUES ('complaint-evidence', 'complaint-evidence', false)
ON CONFLICT (id) DO UPDATE SET public = false;

ALTER TABLE public.grievances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.grievance_updates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.grievance_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.emergency_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.emergency_report_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notification_deliveries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.grievances, public.grievance_updates, public.grievance_evidence,
  public.emergency_reports, public.emergency_report_evidence, public.notifications,
  public.notification_deliveries FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.grievances, public.grievance_updates, public.grievance_evidence,
  public.emergency_reports, public.notifications TO authenticated;
GRANT INSERT (submitter_user_id, category, subject, description, fare_record_id,
  ride_booking_id, related_driver_id) ON public.grievances TO authenticated;
GRANT INSERT (grievance_id, author_user_id, update_type, body) ON public.grievance_updates TO authenticated;
GRANT INSERT (reporter_user_id, ride_booking_id, report_type, description, latitude, longitude)
  ON public.emergency_reports TO authenticated;
GRANT UPDATE (read_at) ON public.notifications TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.grievances, public.grievance_updates,
  public.grievance_evidence, public.emergency_reports, public.emergency_report_evidence,
  public.notifications, public.notification_deliveries TO service_role;

CREATE POLICY grievances_select_submitter ON public.grievances
  FOR SELECT TO authenticated USING (
    public.has_active_role('passenger') AND submitter_user_id = (SELECT auth.uid()));
CREATE POLICY grievances_select_assigned_police ON public.grievances
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND assigned_to = (SELECT auth.uid()));
CREATE POLICY grievances_select_admin_oversight ON public.grievances
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY grievances_insert_passenger ON public.grievances
  FOR INSERT TO authenticated WITH CHECK (
    public.has_active_role('passenger') AND submitter_user_id = (SELECT auth.uid())
    AND status = 'submitted' AND assigned_to IS NULL
    AND (fare_record_id IS NULL OR EXISTS (SELECT 1 FROM public.fare_records fr
      WHERE fr.id = grievances.fare_record_id AND fr.passenger_user_id = (SELECT auth.uid())))
    AND (ride_booking_id IS NULL OR EXISTS (SELECT 1 FROM public.ride_bookings b
      WHERE b.id = grievances.ride_booking_id AND b.passenger_user_id = (SELECT auth.uid())))
    AND (related_driver_id IS NULL OR ride_booking_id IS NULL OR EXISTS (
      SELECT 1 FROM public.ride_bookings b
      WHERE b.id = grievances.ride_booking_id AND b.driver_id = grievances.related_driver_id)));

CREATE POLICY grievance_updates_select_submitter ON public.grievance_updates
  FOR SELECT TO authenticated USING (
    visibility = 'public_to_participants' AND EXISTS (
      SELECT 1 FROM public.grievances g WHERE g.id = grievance_updates.grievance_id
        AND g.submitter_user_id = (SELECT auth.uid())));
CREATE POLICY grievance_updates_select_assigned_staff ON public.grievance_updates
  FOR SELECT TO authenticated USING (
    (public.has_active_role('admin') OR (public.has_active_role('police') AND EXISTS (
      SELECT 1 FROM public.grievances g WHERE g.id = grievance_updates.grievance_id
        AND g.assigned_to = (SELECT auth.uid())))));
CREATE POLICY grievance_updates_insert_passenger_comment ON public.grievance_updates
  FOR INSERT TO authenticated WITH CHECK (
    public.has_active_role('passenger') AND author_user_id = (SELECT auth.uid())
    AND update_type = 'comment' AND visibility = 'public_to_participants'
    AND EXISTS (SELECT 1 FROM public.grievances g WHERE g.id = grievance_updates.grievance_id
      AND g.submitter_user_id = (SELECT auth.uid())));
CREATE POLICY grievance_evidence_select_submitter ON public.grievance_evidence
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.grievances g WHERE g.id = grievance_evidence.grievance_id
      AND g.submitter_user_id = (SELECT auth.uid())));
CREATE POLICY grievance_evidence_select_assigned_staff ON public.grievance_evidence
  FOR SELECT TO authenticated USING (
    public.has_active_role('admin') OR (public.has_active_role('police') AND EXISTS (
      SELECT 1 FROM public.grievances g WHERE g.id = grievance_evidence.grievance_id
        AND g.assigned_to = (SELECT auth.uid()))));

CREATE POLICY emergency_reports_select_reporter ON public.emergency_reports
  FOR SELECT TO authenticated USING (
    reporter_user_id = (SELECT auth.uid()) AND (public.has_active_role('passenger') OR public.has_active_role('driver')));
CREATE POLICY emergency_reports_select_assigned_police ON public.emergency_reports
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND assigned_responder_id = (SELECT auth.uid()));
CREATE POLICY emergency_reports_select_admin_oversight ON public.emergency_reports
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY emergency_reports_insert_reporter ON public.emergency_reports
  FOR INSERT TO authenticated WITH CHECK (
    reporter_user_id = (SELECT auth.uid()) AND status = 'reported' AND assigned_responder_id IS NULL
    AND (public.has_active_role('passenger') OR public.has_active_role('driver'))
    AND (ride_booking_id IS NULL OR EXISTS (SELECT 1 FROM public.ride_bookings b
      WHERE b.id = emergency_reports.ride_booking_id
        AND (b.passenger_user_id = (SELECT auth.uid()) OR EXISTS (
          SELECT 1 FROM public.drivers d WHERE d.id = b.driver_id AND d.user_id = (SELECT auth.uid()))))));
CREATE POLICY emergency_evidence_select_reporter ON public.emergency_report_evidence
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.emergency_reports e WHERE e.id = emergency_report_evidence.emergency_report_id
      AND e.reporter_user_id = (SELECT auth.uid())));
CREATE POLICY emergency_evidence_select_staff ON public.emergency_report_evidence
  FOR SELECT TO authenticated USING (
    public.has_active_role('admin') OR (public.has_active_role('police') AND EXISTS (
      SELECT 1 FROM public.emergency_reports e WHERE e.id = emergency_report_evidence.emergency_report_id
        AND e.assigned_responder_id = (SELECT auth.uid()))));

CREATE POLICY notifications_select_recipient ON public.notifications
  FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
CREATE POLICY notifications_update_recipient_read_at ON public.notifications
  FOR UPDATE TO authenticated USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));
CREATE POLICY notification_deliveries_select_recipient ON public.notification_deliveries
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.notifications n WHERE n.id = notification_deliveries.notification_id
      AND n.user_id = (SELECT auth.uid())));

-- Storage object access for complaint evidence is through trusted backend
-- authorization. No authenticated direct object policy or public bucket exists.
COMMENT ON TABLE public.grievances IS
  'Passenger complaints with required reference number, approved category and status vocabulary. Assigned staff can access only assigned cases; admin access is oversight.';
COMMENT ON TABLE public.emergency_reports IS
  'Restricted safety report intake. It is not a replacement for official emergency services; response authority, service levels and escalation rules remain pending.';
COMMENT ON TABLE public.notification_deliveries IS
  'Channel delivery/retry metadata. In-app notification remains persisted independently of push, email or SMS delivery success.';
