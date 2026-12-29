-- PS-5 Migration 7: police inspections, violations, enforcement and evidence.
-- Administrative read access is oversight-only; police decisions are not
-- silently overwritten by an administrator operation.

CREATE TABLE public.inspections (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  officer_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  driver_id uuid REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  ride_booking_id uuid REFERENCES public.ride_bookings (id) ON DELETE SET NULL,
  inspection_type text NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('clear', 'issue_found', 'follow_up_required')),
  notes text,
  inspected_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (driver_id IS NOT NULL OR vehicle_id IS NOT NULL)
);
CREATE INDEX inspections_officer_time_idx ON public.inspections (officer_user_id, inspected_at DESC);
CREATE INDEX inspections_driver_time_idx ON public.inspections (driver_id, inspected_at DESC) WHERE driver_id IS NOT NULL;
CREATE INDEX inspections_vehicle_time_idx ON public.inspections (vehicle_id, inspected_at DESC) WHERE vehicle_id IS NOT NULL;
CREATE INDEX inspections_booking_time_idx ON public.inspections (ride_booking_id, inspected_at DESC) WHERE ride_booking_id IS NOT NULL;

CREATE TABLE public.violations (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  inspection_id uuid NOT NULL REFERENCES public.inspections (id) ON DELETE RESTRICT,
  officer_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  driver_id uuid REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  category text NOT NULL,
  description text NOT NULL,
  status text NOT NULL DEFAULT 'recorded' CHECK (status IN ('recorded', 'under_review', 'upheld', 'dismissed', 'closed')),
  recorded_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (driver_id IS NOT NULL OR vehicle_id IS NOT NULL),
  CHECK ((reviewed_by IS NULL) = (reviewed_at IS NULL))
);
CREATE INDEX violations_inspection_time_idx ON public.violations (inspection_id, recorded_at DESC);
CREATE INDEX violations_driver_status_idx ON public.violations (driver_id, status, recorded_at DESC) WHERE driver_id IS NOT NULL;
CREATE INDEX violations_vehicle_status_idx ON public.violations (vehicle_id, status, recorded_at DESC) WHERE vehicle_id IS NOT NULL;
CREATE INDEX violations_officer_time_idx ON public.violations (officer_user_id, recorded_at DESC);

CREATE TABLE public.enforcement_actions (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  violation_id uuid REFERENCES public.violations (id) ON DELETE RESTRICT,
  inspection_id uuid REFERENCES public.inspections (id) ON DELETE RESTRICT,
  officer_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  driver_id uuid REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  action_type text NOT NULL CHECK (action_type IN ('warning', 'suspension', 'suspension_lifted', 'vehicle_restriction', 'restriction_lifted', 'other')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'under_review', 'upheld', 'reversed', 'closed')),
  reason text NOT NULL,
  effective_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  ends_at timestamptz,
  reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (violation_id IS NOT NULL OR inspection_id IS NOT NULL),
  CHECK (driver_id IS NOT NULL OR vehicle_id IS NOT NULL),
  CHECK (ends_at IS NULL OR ends_at > effective_at),
  CHECK ((reviewed_by IS NULL) = (reviewed_at IS NULL))
);
CREATE INDEX enforcement_actions_driver_status_idx ON public.enforcement_actions (driver_id, status, effective_at DESC) WHERE driver_id IS NOT NULL;
CREATE INDEX enforcement_actions_vehicle_status_idx ON public.enforcement_actions (vehicle_id, status, effective_at DESC) WHERE vehicle_id IS NOT NULL;
CREATE INDEX enforcement_actions_officer_time_idx ON public.enforcement_actions (officer_user_id, effective_at DESC);

CREATE TABLE public.enforcement_action_history (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  enforcement_action_id uuid NOT NULL REFERENCES public.enforcement_actions (id) ON DELETE RESTRICT,
  actor_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  old_status text,
  new_status text NOT NULL,
  action text NOT NULL,
  remarks text,
  occurred_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX enforcement_action_history_action_time_idx
  ON public.enforcement_action_history (enforcement_action_id, occurred_at DESC);

CREATE TABLE public.evidence (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  inspection_id uuid REFERENCES public.inspections (id) ON DELETE RESTRICT,
  violation_id uuid REFERENCES public.violations (id) ON DELETE RESTRICT,
  enforcement_action_id uuid REFERENCES public.enforcement_actions (id) ON DELETE RESTRICT,
  submitted_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  storage_bucket text NOT NULL DEFAULT 'enforcement-evidence' CHECK (storage_bucket = 'enforcement-evidence'),
  storage_path text NOT NULL CHECK (pg_catalog.btrim(storage_path) <> ''),
  media_type text,
  byte_size bigint CHECK (byte_size IS NULL OR byte_size > 0),
  checksum_sha256 bytea,
  captured_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (num_nonnulls(inspection_id, violation_id, enforcement_action_id) >= 1),
  UNIQUE (storage_bucket, storage_path)
);
CREATE INDEX evidence_inspection_idx ON public.evidence (inspection_id) WHERE inspection_id IS NOT NULL;
CREATE INDEX evidence_violation_idx ON public.evidence (violation_id) WHERE violation_id IS NOT NULL;
CREATE INDEX evidence_action_idx ON public.evidence (enforcement_action_id) WHERE enforcement_action_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.require_active_police_attribution()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.user_roles ur
    WHERE ur.user_id = NEW.officer_user_id AND ur.role = 'police' AND ur.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'An active traffic police role is required for this enforcement record';
  END IF;
  IF TG_TABLE_NAME = 'violations' AND NOT EXISTS (
    SELECT 1 FROM public.inspections i
    WHERE i.id = NEW.inspection_id AND i.officer_user_id = NEW.officer_user_id
      AND (NEW.driver_id IS NULL OR i.driver_id = NEW.driver_id)
      AND (NEW.vehicle_id IS NULL OR i.vehicle_id = NEW.vehicle_id)
  ) THEN
    RAISE EXCEPTION 'Violation officer and subject must match the linked inspection';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.require_active_police_attribution() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER inspections_require_police BEFORE INSERT ON public.inspections
FOR EACH ROW EXECUTE FUNCTION public.require_active_police_attribution();
CREATE TRIGGER violations_require_police BEFORE INSERT ON public.violations
FOR EACH ROW EXECUTE FUNCTION public.require_active_police_attribution();
CREATE TRIGGER enforcement_actions_require_police BEFORE INSERT ON public.enforcement_actions
FOR EACH ROW EXECUTE FUNCTION public.require_active_police_attribution();

CREATE TRIGGER violations_set_updated_at BEFORE UPDATE ON public.violations
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER enforcement_actions_set_updated_at BEFORE UPDATE ON public.enforcement_actions
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.apply_ps5_enforcement_restriction()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.action_type = 'suspension' AND NEW.status = 'active' AND NEW.driver_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.officer_user_id AND ur.role = 'police' AND ur.revoked_at IS NULL) THEN
      RAISE EXCEPTION 'Active traffic police officer is required for a driver suspension';
    END IF;
    UPDATE public.drivers SET status = 'suspended', is_online = false,
      suspended_at = NEW.effective_at, suspended_by = NEW.officer_user_id,
      suspension_reason = NEW.reason, suspension_remarks = NEW.review_note
    WHERE id = NEW.driver_id AND status = 'active';
    IF NOT FOUND THEN RAISE EXCEPTION 'Only an active driver can receive this suspension'; END IF;
  ELSIF NEW.action_type = 'vehicle_restriction' AND NEW.status = 'active' AND NEW.vehicle_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.officer_user_id AND ur.role = 'police' AND ur.revoked_at IS NULL) THEN
      RAISE EXCEPTION 'Active traffic police officer is required for a vehicle restriction';
    END IF;
    UPDATE public.vehicles SET status = 'suspended'
    WHERE id = NEW.vehicle_id AND status = 'active';
    IF NOT FOUND THEN RAISE EXCEPTION 'Only an active vehicle can receive this restriction'; END IF;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.apply_ps5_enforcement_restriction() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER enforcement_action_apply_restriction
BEFORE INSERT ON public.enforcement_actions
FOR EACH ROW EXECUTE FUNCTION public.apply_ps5_enforcement_restriction();

INSERT INTO storage.buckets (id, name, public)
VALUES ('enforcement-evidence', 'enforcement-evidence', false)
ON CONFLICT (id) DO UPDATE SET public = false;

ALTER TABLE public.inspections ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.violations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.enforcement_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.enforcement_action_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inspections, public.violations, public.enforcement_actions,
  public.enforcement_action_history, public.evidence FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inspections, public.violations, public.enforcement_actions,
  public.enforcement_action_history, public.evidence TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.inspections, public.violations,
  public.enforcement_actions, public.enforcement_action_history, public.evidence TO service_role;

CREATE POLICY inspections_select_own_officer ON public.inspections
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND officer_user_id = (SELECT auth.uid()));
CREATE POLICY inspections_select_admin_oversight ON public.inspections
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY violations_select_own_officer ON public.violations
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND officer_user_id = (SELECT auth.uid()));
CREATE POLICY violations_select_admin_oversight ON public.violations
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY enforcement_actions_select_own_officer ON public.enforcement_actions
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND officer_user_id = (SELECT auth.uid()));
CREATE POLICY enforcement_actions_select_admin_oversight ON public.enforcement_actions
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY enforcement_history_select_police_admin ON public.enforcement_action_history
  FOR SELECT TO authenticated USING (
    public.has_active_role('admin') OR (public.has_active_role('police') AND EXISTS (
      SELECT 1 FROM public.enforcement_actions ea WHERE ea.id = enforcement_action_history.enforcement_action_id
        AND ea.officer_user_id = (SELECT auth.uid()))));
CREATE POLICY evidence_select_own_officer ON public.evidence
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND submitted_by = (SELECT auth.uid()));
CREATE POLICY evidence_select_admin_oversight ON public.evidence
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));

-- Metadata does not make objects public. Upload/download is performed through
-- trusted server-issued short-lived access after case authorization. M9 adds
-- tightly scoped document/inspection access for M2 identity documents.
COMMENT ON TABLE public.evidence IS
  'Metadata for objects in the private enforcement-evidence bucket. No public URLs. Trusted backend authorization is required for object access.';
COMMENT ON TABLE public.enforcement_actions IS
  'Officer-attributed enforcement decisions. Administrator oversight is read-only and does not imply authority to silently override police decisions.';
COMMENT ON COLUMN public.drivers.status IS
  'An active suspension prevents the driver from going online or receiving new ride offers; enforcement changes are attributed and audited.';
