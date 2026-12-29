-- PS-5 Migration 9: append-only audit records and narrowly scoped police
-- document access grants. Storage buckets remain private.

CREATE TABLE public.audit_logs (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  actor_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  actor_role text CHECK (actor_role IS NULL OR actor_role IN ('admin', 'police', 'driver', 'passenger')),
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  before_data jsonb,
  after_data jsonb,
  request_id text,
  ip_hash bytea,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE TABLE public.security_events (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  actor_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  actor_role text CHECK (actor_role IS NULL OR actor_role IN ('admin', 'police', 'driver', 'passenger')),
  event_type text NOT NULL,
  entity_type text,
  entity_id uuid,
  severity text NOT NULL DEFAULT 'info' CHECK (severity IN ('info', 'warning', 'critical')),
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurred_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX security_events_actor_time_idx ON public.security_events (actor_user_id, occurred_at DESC);
CREATE INDEX security_events_type_time_idx ON public.security_events (event_type, occurred_at DESC);
CREATE INDEX audit_logs_actor_time_idx ON public.audit_logs (actor_user_id, created_at DESC);
CREATE INDEX audit_logs_entity_time_idx ON public.audit_logs (entity_type, entity_id, created_at DESC);
CREATE INDEX audit_logs_action_time_idx ON public.audit_logs (action, created_at DESC);

CREATE TABLE public.document_access_grants (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  police_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  inspection_id uuid NOT NULL REFERENCES public.inspections (id) ON DELETE RESTRICT,
  driver_document_id uuid REFERENCES public.driver_documents (id) ON DELETE RESTRICT,
  vehicle_document_id uuid REFERENCES public.vehicle_documents (id) ON DELETE RESTRICT,
  granted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  revoked_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  CHECK ((driver_document_id IS NOT NULL) <> (vehicle_document_id IS NOT NULL)),
  CHECK (expires_at > granted_at),
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);
CREATE INDEX document_access_grants_police_expiry_idx
  ON public.document_access_grants (police_user_id, expires_at)
  WHERE revoked_at IS NULL;
CREATE INDEX document_access_grants_driver_document_idx
  ON public.document_access_grants (driver_document_id, expires_at)
  WHERE driver_document_id IS NOT NULL AND revoked_at IS NULL;
CREATE INDEX document_access_grants_vehicle_document_idx
  ON public.document_access_grants (vehicle_document_id, expires_at)
  WHERE vehicle_document_id IS NOT NULL AND revoked_at IS NULL;
CREATE INDEX document_access_grants_inspection_idx
  ON public.document_access_grants (inspection_id);

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.security_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.document_access_grants ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.audit_logs, public.security_events, public.document_access_grants FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.audit_logs, public.security_events TO authenticated;
GRANT SELECT (id, police_user_id, inspection_id, driver_document_id,
  vehicle_document_id, granted_at, expires_at, revoked_at)
  ON public.document_access_grants TO authenticated;
REVOKE ALL ON public.audit_logs FROM service_role;
GRANT SELECT, INSERT ON public.audit_logs TO service_role;
GRANT SELECT, INSERT ON public.security_events TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.document_access_grants TO service_role;

CREATE OR REPLACE FUNCTION public.reject_audit_log_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $function$
BEGIN
  RAISE EXCEPTION 'audit_logs is append-only';
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.reject_audit_log_mutation() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reject_audit_log_mutation() TO service_role;
CREATE TRIGGER audit_logs_append_only
BEFORE UPDATE OR DELETE ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION public.reject_audit_log_mutation();

CREATE POLICY audit_logs_select_admin ON public.audit_logs
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY audit_logs_select_police_own ON public.audit_logs
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND actor_user_id = (SELECT auth.uid())
  );
CREATE POLICY security_events_select_admin ON public.security_events
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY security_events_select_police_own ON public.security_events
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND actor_user_id = (SELECT auth.uid()));
CREATE POLICY document_access_grants_select_police_own ON public.document_access_grants
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND police_user_id = (SELECT auth.uid())
  );
CREATE POLICY document_access_grants_select_admin ON public.document_access_grants
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));

-- Authorised police may see document metadata only while a trusted backend
-- grant is live, the grant is tied to their own inspection, and the user's
-- canonical active role is still police. This supplements, without replacing,
-- the owner/admin policies created in Migration 2.
CREATE POLICY driver_documents_select_police_grant ON public.driver_documents
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND EXISTS (
      SELECT 1
      FROM public.document_access_grants g
      JOIN public.inspections i ON i.id = g.inspection_id
      WHERE g.driver_document_id = driver_documents.id
        AND g.police_user_id = (SELECT auth.uid())
        AND i.officer_user_id = (SELECT auth.uid())
        AND g.revoked_at IS NULL
        AND g.expires_at > pg_catalog.now()
    )
  );
CREATE POLICY vehicle_documents_select_police_grant ON public.vehicle_documents
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') AND EXISTS (
      SELECT 1
      FROM public.document_access_grants g
      JOIN public.inspections i ON i.id = g.inspection_id
      WHERE g.vehicle_document_id = vehicle_documents.id
        AND g.police_user_id = (SELECT auth.uid())
        AND i.officer_user_id = (SELECT auth.uid())
        AND g.revoked_at IS NULL
        AND g.expires_at > pg_catalog.now()
    )
  );

-- Private Storage read policies are narrowly scoped to an exact document
-- object and its active inspection-bound grant. No bucket is made public and
-- no public URL is created. Grant creation/revocation is service-role only.
CREATE POLICY driver_documents_object_read_police_grant
  ON storage.objects FOR SELECT TO authenticated USING (
    bucket_id = 'driver-documents'
    AND public.has_active_role('police')
    AND EXISTS (
      SELECT 1
      FROM public.driver_documents dd
      JOIN public.document_access_grants g ON g.driver_document_id = dd.id
      JOIN public.inspections i ON i.id = g.inspection_id
      WHERE dd.storage_bucket = storage.objects.bucket_id
        AND dd.storage_path = storage.objects.name
        AND g.police_user_id = (SELECT auth.uid())
        AND i.officer_user_id = (SELECT auth.uid())
        AND g.revoked_at IS NULL
        AND g.expires_at > pg_catalog.now()
    )
  );
CREATE POLICY vehicle_documents_object_read_police_grant
  ON storage.objects FOR SELECT TO authenticated USING (
    bucket_id = 'vehicle-documents'
    AND public.has_active_role('police')
    AND EXISTS (
      SELECT 1
      FROM public.vehicle_documents vd
      JOIN public.document_access_grants g ON g.vehicle_document_id = vd.id
      JOIN public.inspections i ON i.id = g.inspection_id
      WHERE vd.storage_bucket = storage.objects.bucket_id
        AND vd.storage_path = storage.objects.name
        AND g.police_user_id = (SELECT auth.uid())
        AND i.officer_user_id = (SELECT auth.uid())
        AND g.revoked_at IS NULL
        AND g.expires_at > pg_catalog.now()
    )
  );

CREATE OR REPLACE FUNCTION public.audit_document_access_grant()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_role text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.inspections AS i
      JOIN public.user_roles AS ur
        ON ur.user_id = NEW.police_user_id
       AND ur.role = 'police'
       AND ur.revoked_at IS NULL
      WHERE i.id = NEW.inspection_id
        AND i.officer_user_id = NEW.police_user_id
        AND (
          (NEW.driver_document_id IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.driver_documents AS dd
            WHERE dd.id = NEW.driver_document_id AND dd.driver_id = i.driver_id
          ))
          OR (NEW.vehicle_document_id IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.vehicle_documents AS vd
            WHERE vd.id = NEW.vehicle_document_id AND vd.vehicle_id = i.vehicle_id
          ))
        )
    ) THEN
      RAISE EXCEPTION 'document access grant must match an active police officer inspection and its subject';
    END IF;
    INSERT INTO public.audit_logs (
      actor_user_id, actor_role, action, entity_type, entity_id, after_data
    ) VALUES (
      NEW.police_user_id, 'police', 'document_access.grant',
      'document_access_grants', NEW.id,
      pg_catalog.jsonb_build_object(
        'inspection_id', NEW.inspection_id,
        'driver_document_id', NEW.driver_document_id,
        'vehicle_document_id', NEW.vehicle_document_id,
        'expires_at', NEW.expires_at
      )
    );
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' AND OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL THEN
    SELECT ur.role INTO v_actor_role
    FROM public.user_roles AS ur
    WHERE ur.user_id = NEW.revoked_by AND ur.revoked_at IS NULL
    LIMIT 1;
    INSERT INTO public.audit_logs (
      actor_user_id, actor_role, action, entity_type, entity_id, before_data, after_data
    ) VALUES (
      NEW.revoked_by, v_actor_role, 'document_access.revoke',
      'document_access_grants', NEW.id,
      pg_catalog.jsonb_build_object('revoked_at', OLD.revoked_at),
      pg_catalog.jsonb_build_object('revoked_at', NEW.revoked_at)
    );
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.audit_document_access_grant() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.audit_document_access_grant() TO service_role;
CREATE TRIGGER document_access_grant_audit
AFTER INSERT OR UPDATE OF revoked_at ON public.document_access_grants
FOR EACH ROW EXECUTE FUNCTION public.audit_document_access_grant();

-- Append minimal, redacted audit facts for high-impact state/history rows.
-- Avoid storing full row JSON, document paths, OTP hashes, QR hashes, or payment secrets.
CREATE OR REPLACE FUNCTION public.audit_ps5_sensitive_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_role text;
  v_action text;
  v_entity text := TG_TABLE_NAME;
  v_entity_id uuid;
  v_details jsonb := '{}'::jsonb;
BEGIN
  IF TG_TABLE_NAME = 'user_roles' THEN
    v_actor := CASE WHEN TG_OP = 'INSERT' THEN NEW.granted_by ELSE NEW.revoked_by END;
    v_role := NEW.role;
    v_entity_id := NEW.user_id;
    v_action := CASE WHEN TG_OP = 'INSERT' THEN 'role.assigned' ELSE 'role.revoked' END;
    v_details := pg_catalog.jsonb_build_object('role', NEW.role, 'role_row_id', NEW.id);
  ELSIF TG_TABLE_NAME = 'driver_review_history' THEN
    v_actor := NEW.reviewer_id; v_role := NEW.reviewer_role; v_entity_id := NEW.driver_id;
    v_action := 'driver.reviewed';
  ELSIF TG_TABLE_NAME = 'vehicle_review_history' THEN
    v_actor := NEW.reviewer_id; v_role := NEW.reviewer_role; v_entity_id := NEW.vehicle_id;
    v_action := 'vehicle.reviewed';
  ELSIF TG_TABLE_NAME = 'night_permit_review_history' THEN
    v_actor := NEW.officer_user_id; v_role := 'police'; v_entity_id := NEW.permit_id;
    v_action := 'night_permit.' || NEW.action;
  ELSIF TG_TABLE_NAME = 'night_permit_verifications' THEN
    v_actor := NEW.officer_user_id; v_role := 'police'; v_entity_id := NEW.permit_id;
    v_action := 'qr.verified';
    v_details := pg_catalog.jsonb_build_object('result', NEW.result, 'driver_id', NEW.driver_id);
  ELSIF TG_TABLE_NAME = 'qr_credentials' THEN
    v_actor := CASE WHEN NEW.status = 'revoked' THEN NEW.revoked_by ELSE NEW.created_by END;
    v_entity_id := NEW.driver_id;
    v_action := CASE
      WHEN TG_OP = 'INSERT' THEN 'qr.issued'
      WHEN NEW.status = 'revoked' THEN 'qr.revoked'
      ELSE 'qr.expired'
    END;
    v_details := pg_catalog.jsonb_build_object('credential_id', NEW.id, 'permit_id', NEW.permit_id);
  ELSIF TG_TABLE_NAME = 'fare_rules' THEN
    v_actor := CASE WHEN NEW.status = 'active' THEN NULL ELSE NEW.created_by END;
    v_entity_id := NEW.id;
    v_action := CASE WHEN NEW.status = 'active' THEN 'fare_policy.activated' ELSE 'fare_policy.changed' END;
    v_details := pg_catalog.jsonb_build_object('policy_version', NEW.policy_version, 'status', NEW.status);
  ELSIF TG_TABLE_NAME = 'ride_state_history' THEN
    v_actor := NEW.actor_user_id; v_entity_id := NEW.booking_id;
    v_action := 'ride.state_changed';
    v_details := pg_catalog.jsonb_build_object('old_status', NEW.old_status, 'new_status', NEW.new_status);
  ELSIF TG_TABLE_NAME = 'inspections' THEN
    v_actor := NEW.officer_user_id; v_role := 'police'; v_entity_id := NEW.id;
    v_action := 'inspection.created';
    v_details := pg_catalog.jsonb_build_object('driver_id', NEW.driver_id, 'vehicle_id', NEW.vehicle_id, 'outcome', NEW.outcome);
  ELSIF TG_TABLE_NAME = 'violations' THEN
    v_actor := NEW.officer_user_id; v_role := 'police'; v_entity_id := NEW.id;
    v_action := 'violation.recorded';
    v_details := pg_catalog.jsonb_build_object('driver_id', NEW.driver_id, 'vehicle_id', NEW.vehicle_id, 'category', NEW.category);
  ELSIF TG_TABLE_NAME = 'enforcement_actions' THEN
    v_actor := NEW.officer_user_id; v_role := 'police'; v_entity_id := NEW.id;
    v_action := 'enforcement.' || NEW.action_type;
    v_details := pg_catalog.jsonb_build_object('driver_id', NEW.driver_id, 'vehicle_id', NEW.vehicle_id, 'status', NEW.status);
  ELSIF TG_TABLE_NAME = 'payment_status_history' THEN
    v_actor := NEW.actor_user_id; v_entity_id := NEW.payment_id;
    v_action := 'payment.state_changed';
    v_details := pg_catalog.jsonb_build_object('old_status', NEW.old_status, 'new_status', NEW.new_status, 'source', NEW.source);
  ELSIF TG_TABLE_NAME = 'payment_disputes' THEN
    v_actor := CASE WHEN TG_OP = 'INSERT' THEN NEW.passenger_user_id ELSE NEW.reviewed_by END;
    v_entity_id := NEW.id;
    v_action := CASE WHEN TG_OP = 'INSERT' THEN 'payment.dispute_opened' ELSE 'payment.dispute_reviewed' END;
    v_details := pg_catalog.jsonb_build_object('payment_id', NEW.payment_id, 'status', NEW.status);
  ELSIF TG_TABLE_NAME = 'enforcement_action_history' THEN
    v_actor := NEW.actor_user_id; v_role := 'police'; v_entity_id := NEW.enforcement_action_id;
    v_action := 'enforcement.' || NEW.action;
  ELSIF TG_TABLE_NAME = 'grievance_updates' THEN
    v_actor := NEW.author_user_id; v_entity_id := NEW.grievance_id;
    v_action := 'complaint.updated';
    v_details := pg_catalog.jsonb_build_object('update_type', NEW.update_type, 'new_status', NEW.new_status);
  ELSIF TG_TABLE_NAME = 'grievances' THEN
    v_actor := CASE WHEN TG_OP = 'INSERT' THEN NEW.submitter_user_id ELSE NULL END; v_entity_id := NEW.id;
    v_action := CASE WHEN TG_OP = 'INSERT' THEN 'complaint.created' ELSE 'complaint.changed' END;
    v_details := pg_catalog.jsonb_build_object('reference_number', NEW.reference_number, 'status', NEW.status);
  ELSIF TG_TABLE_NAME = 'emergency_reports' THEN
    v_actor := CASE WHEN TG_OP = 'INSERT' THEN NEW.reporter_user_id ELSE NULL END;
    v_entity_id := NEW.id;
    v_action := CASE WHEN TG_OP = 'INSERT' THEN 'emergency.reported' ELSE 'emergency.updated' END;
    v_details := pg_catalog.jsonb_build_object('report_type', NEW.report_type, 'status', NEW.status);
  ELSE
    RETURN NEW;
  END IF;

  IF v_role IS NULL AND v_actor IS NOT NULL THEN
    SELECT ur.role INTO v_role FROM public.user_roles ur
      WHERE ur.user_id = v_actor AND ur.revoked_at IS NULL LIMIT 1;
  END IF;
  INSERT INTO public.audit_logs (actor_user_id, actor_role, action, entity_type, entity_id, after_data)
  VALUES (v_actor, v_role, v_action, v_entity, v_entity_id, v_details);
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.audit_ps5_sensitive_event() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER user_roles_audit AFTER INSERT OR UPDATE OF revoked_at ON public.user_roles
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER driver_review_audit AFTER INSERT ON public.driver_review_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER vehicle_review_audit AFTER INSERT ON public.vehicle_review_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER permit_review_audit AFTER INSERT ON public.night_permit_review_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER qr_verification_audit AFTER INSERT ON public.night_permit_verifications
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER qr_credential_audit AFTER INSERT OR UPDATE OF status ON public.qr_credentials
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER fare_rule_audit AFTER INSERT OR UPDATE OF status ON public.fare_rules
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER ride_state_audit AFTER INSERT ON public.ride_state_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER payment_state_audit AFTER INSERT ON public.payment_status_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER payment_dispute_audit AFTER INSERT OR UPDATE OF status ON public.payment_disputes
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER inspection_audit AFTER INSERT ON public.inspections
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER violation_audit AFTER INSERT ON public.violations
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER enforcement_action_audit AFTER INSERT ON public.enforcement_actions
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER enforcement_history_audit AFTER INSERT ON public.enforcement_action_history
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER grievance_update_audit AFTER INSERT ON public.grievance_updates
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER grievance_audit AFTER INSERT OR UPDATE OF status, assigned_to ON public.grievances
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();
CREATE TRIGGER emergency_report_audit AFTER INSERT OR UPDATE OF status ON public.emergency_reports
FOR EACH ROW EXECUTE FUNCTION public.audit_ps5_sensitive_event();

-- Force the evidence bucket to stay private. M8 has created complaint-evidence;
-- M7 created enforcement-evidence. Object bytes remain trusted-backend mediated.
INSERT INTO storage.buckets (id, name, public)
VALUES ('enforcement-evidence', 'enforcement-evidence', false)
ON CONFLICT (id) DO UPDATE SET public = false;

COMMENT ON TABLE public.document_access_grants IS
  'Short-lived per-document police access, bound to the requesting officer''s inspection. Only trusted backend processes may create or revoke grants; duration policy remains to be configured by that backend. Do not issue signed URLs whose lifetime outlasts this grant; prefer authenticated Storage reads so RLS is rechecked.';
COMMENT ON TABLE public.audit_logs IS
  'Append-only sensitive-action audit log. Ordinary clients cannot insert, update, or delete rows; trusted operations must write redacted audit records.';
COMMENT ON POLICY driver_documents_object_read_police_grant ON storage.objects IS
  'Allows an active police officer to read only the exact driver document covered by that officer''s unexpired, unrevoked inspection-bound trusted access grant.';
COMMENT ON POLICY vehicle_documents_object_read_police_grant ON storage.objects IS
  'Allows an active police officer to read only the exact vehicle document covered by that officer''s unexpired, unrevoked inspection-bound trusted access grant.';
