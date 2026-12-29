-- PS-5 Migration 4: night permits, permit history, QR credentials and checks.

CREATE TABLE public.night_permits (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  driver_id uuid NOT NULL REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid NOT NULL REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  valid_from timestamptz NOT NULL,
  valid_until timestamptz NOT NULL,
  purpose text NOT NULL,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'revoked', 'expired')),
  decision_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  decision_at timestamptz,
  decision_note text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (id, driver_id),
  CHECK (valid_until > valid_from),
  CHECK ((decision_by IS NULL) = (decision_at IS NULL))
);
CREATE INDEX night_permits_driver_status_idx ON public.night_permits (driver_id, status);
CREATE INDEX night_permits_vehicle_status_idx ON public.night_permits (vehicle_id, status);
CREATE INDEX night_permits_status_window_idx ON public.night_permits (status, valid_from, valid_until);

CREATE TABLE public.night_permit_review_history (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  permit_id uuid NOT NULL REFERENCES public.night_permits (id) ON DELETE RESTRICT,
  officer_user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  action text NOT NULL CHECK (action IN ('approved', 'rejected', 'revoked')),
  remarks text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX night_permit_review_history_permit_time_idx
  ON public.night_permit_review_history (permit_id, created_at DESC);
CREATE INDEX night_permit_review_history_officer_time_idx
  ON public.night_permit_review_history (officer_user_id, created_at DESC);

CREATE TABLE public.qr_credentials (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  permit_id uuid NOT NULL,
  driver_id uuid NOT NULL REFERENCES public.drivers (id) ON DELETE RESTRICT,
  token_hash bytea NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked', 'expired')),
  issued_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  revoked_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  FOREIGN KEY (permit_id, driver_id)
    REFERENCES public.night_permits (id, driver_id) ON DELETE RESTRICT,
  CHECK (expires_at > issued_at),
  CHECK ((status = 'revoked') = (revoked_at IS NOT NULL))
);
CREATE UNIQUE INDEX qr_credentials_one_active_per_verified_driver_uidx
  ON public.qr_credentials (driver_id) WHERE status = 'active';
CREATE INDEX qr_credentials_permit_status_idx ON public.qr_credentials (permit_id, status);
CREATE INDEX qr_credentials_expiry_idx ON public.qr_credentials (expires_at);

CREATE TABLE public.night_permit_verifications (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  permit_id uuid REFERENCES public.night_permits (id) ON DELETE SET NULL,
  driver_id uuid REFERENCES public.drivers (id) ON DELETE SET NULL,
  vehicle_id uuid REFERENCES public.vehicles (id) ON DELETE SET NULL,
  officer_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  checked_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  local_time time NOT NULL,
  timezone text NOT NULL DEFAULT 'Asia/Kolkata' CHECK (timezone = 'Asia/Kolkata'),
  result text NOT NULL CHECK (result IN ('valid', 'missing', 'expired', 'revoked', 'rejected', 'invalid')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX night_permit_verifications_driver_time_idx
  ON public.night_permit_verifications (driver_id, checked_at DESC);
CREATE INDEX night_permit_verifications_officer_time_idx
  ON public.night_permit_verifications (officer_user_id, checked_at DESC);

CREATE TRIGGER night_permits_set_updated_at BEFORE UPDATE ON public.night_permits
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.decide_night_permit(
  p_permit_id uuid,
  p_officer_user_id uuid,
  p_action text,
  p_remarks text DEFAULT NULL
)
RETURNS public.night_permits
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_permit public.night_permits%ROWTYPE;
BEGIN
  IF p_action NOT IN ('approved', 'rejected', 'revoked') THEN
    RAISE EXCEPTION 'Unsupported permit decision';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.user_roles ur
    WHERE ur.user_id = p_officer_user_id AND ur.role = 'police' AND ur.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'An active traffic police officer is required';
  END IF;

  UPDATE public.night_permits
  SET status = p_action,
      decision_by = p_officer_user_id,
      decision_at = pg_catalog.now(),
      decision_note = p_remarks
  WHERE id = p_permit_id
    AND (p_action <> 'approved' OR (
      EXISTS (SELECT 1 FROM public.drivers d WHERE d.id = night_permits.driver_id AND d.status = 'active')
      AND EXISTS (SELECT 1 FROM public.vehicles v WHERE v.id = night_permits.vehicle_id AND v.status = 'active')
      AND EXISTS (SELECT 1 FROM public.vehicle_driver_assignments a
        WHERE a.driver_id = night_permits.driver_id AND a.vehicle_id = night_permits.vehicle_id
          AND a.unassigned_at IS NULL)
    ))
  RETURNING * INTO v_permit;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Permit not found or driver/vehicle is not currently eligible';
  END IF;

  INSERT INTO public.night_permit_review_history (permit_id, officer_user_id, action, remarks)
  VALUES (v_permit.id, p_officer_user_id, p_action, p_remarks);
  RETURN v_permit;
END;
$function$;
REVOKE ALL ON FUNCTION public.decide_night_permit(uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.decide_night_permit(uuid, uuid, text, text) TO service_role;

CREATE OR REPLACE FUNCTION public.regenerate_driver_qr(
  p_permit_id uuid,
  p_token_hash bytea,
  p_expires_at timestamptz,
  p_created_by uuid
)
RETURNS public.qr_credentials
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_permit public.night_permits%ROWTYPE;
  v_credential public.qr_credentials%ROWTYPE;
BEGIN
  IF p_token_hash IS NULL OR pg_catalog.octet_length(p_token_hash) = 0 THEN
    RAISE EXCEPTION 'A non-empty opaque token hash is required';
  END IF;
  SELECT p.* INTO v_permit FROM public.night_permits p
  WHERE p.id = p_permit_id AND p.status = 'approved'
    AND p.valid_from <= pg_catalog.now() AND p.valid_until > pg_catalog.now()
    AND EXISTS (SELECT 1 FROM public.drivers d WHERE d.id = p.driver_id AND d.status = 'active')
    AND EXISTS (SELECT 1 FROM public.vehicles v WHERE v.id = p.vehicle_id AND v.status = 'active')
    AND EXISTS (SELECT 1 FROM public.vehicle_driver_assignments a
      WHERE a.driver_id = p.driver_id AND a.vehicle_id = p.vehicle_id AND a.unassigned_at IS NULL);
  IF NOT FOUND OR p_expires_at <= pg_catalog.now() THEN
    RAISE EXCEPTION 'An active approved permit with a currently verified driver/vehicle is required';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_permit.driver_id::text, 0));

  UPDATE public.qr_credentials
  SET status = 'revoked', revoked_at = pg_catalog.now(), revoked_by = p_created_by
  WHERE driver_id = v_permit.driver_id AND status = 'active';
  INSERT INTO public.qr_credentials (permit_id, driver_id, token_hash, expires_at, created_by)
  VALUES (v_permit.id, v_permit.driver_id, p_token_hash, p_expires_at, p_created_by)
  RETURNING * INTO v_credential;
  RETURN v_credential;
END;
$function$;
REVOKE ALL ON FUNCTION public.regenerate_driver_qr(uuid, bytea, timestamptz, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.regenerate_driver_qr(uuid, bytea, timestamptz, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.verify_driver_qr(
  p_token_hash bytea,
  p_officer_user_id uuid
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_local_time time;
  v_result text := CASE WHEN p_token_hash IS NULL THEN 'missing' ELSE 'invalid' END;
  v_permit_id uuid;
  v_driver_id uuid;
  v_vehicle_id uuid;
  v_credential public.qr_credentials%ROWTYPE;
  v_permit public.night_permits%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.user_roles ur
    WHERE ur.user_id = p_officer_user_id AND ur.role = 'police' AND ur.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'An active traffic police officer is required';
  END IF;
  v_local_time := (v_now AT TIME ZONE 'Asia/Kolkata')::time;
  IF p_token_hash IS NOT NULL THEN
    SELECT q.* INTO v_credential FROM public.qr_credentials q
      WHERE q.token_hash = p_token_hash;
    IF FOUND THEN
      v_permit_id := v_credential.permit_id;
      v_driver_id := v_credential.driver_id;
      SELECT p.* INTO v_permit FROM public.night_permits p WHERE p.id = v_permit_id;
      IF v_credential.status = 'revoked' THEN
        v_result := 'revoked';
      ELSIF v_credential.status = 'expired' OR v_credential.expires_at <= v_now THEN
        v_result := 'expired';
      ELSIF v_permit.status = 'rejected' THEN
        v_result := 'rejected';
      ELSIF v_permit.status = 'revoked' THEN
        v_result := 'revoked';
      ELSIF v_permit.status <> 'approved' THEN
        v_result := 'invalid';
      ELSIF v_permit.valid_from > v_now OR v_permit.valid_until <= v_now THEN
        v_result := 'expired';
      ELSIF NOT EXISTS (SELECT 1 FROM public.drivers d WHERE d.id = v_driver_id AND d.status = 'active') THEN
        v_result := 'invalid';
      ELSIF NOT EXISTS (SELECT 1 FROM public.vehicles v WHERE v.id = v_permit.vehicle_id AND v.status = 'active')
        OR NOT EXISTS (SELECT 1 FROM public.vehicle_driver_assignments a
          WHERE a.driver_id = v_driver_id AND a.vehicle_id = v_permit.vehicle_id AND a.unassigned_at IS NULL) THEN
        v_result := 'invalid';
      ELSE
        v_vehicle_id := v_permit.vehicle_id;
        v_result := 'valid';
      END IF;
    END IF;
  END IF;
  INSERT INTO public.night_permit_verifications (
    permit_id, driver_id, vehicle_id, officer_user_id, checked_at,
    local_time, result)
  VALUES (v_permit_id, v_driver_id, v_vehicle_id, p_officer_user_id,
    v_now, v_local_time, v_result);
  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.verify_driver_qr(bytea, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_driver_qr(bytea, uuid) TO service_role;

ALTER TABLE public.night_permits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.night_permit_review_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qr_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.night_permit_verifications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.night_permits, public.night_permit_review_history,
  public.qr_credentials, public.night_permit_verifications FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, driver_id, vehicle_id, valid_from, valid_until, purpose,
  status, decision_at, created_at, updated_at) ON public.night_permits TO authenticated;
GRANT SELECT ON public.night_permit_review_history, public.night_permit_verifications TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.night_permits,
  public.night_permit_review_history, public.qr_credentials,
  public.night_permit_verifications TO service_role;

CREATE POLICY night_permits_select_owner ON public.night_permits
  FOR SELECT TO authenticated USING (
    public.has_active_role('driver') AND EXISTS (
      SELECT 1 FROM public.drivers d
      WHERE d.id = night_permits.driver_id AND d.user_id = (SELECT auth.uid())
    )
  );
CREATE POLICY night_permits_select_police_admin ON public.night_permits
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') OR public.has_active_role('admin')
  );
CREATE POLICY night_permit_history_select_police_admin ON public.night_permit_review_history
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') OR public.has_active_role('admin')
  );
CREATE POLICY permit_verifications_select_police_admin ON public.night_permit_verifications
  FOR SELECT TO authenticated USING (
    public.has_active_role('police') OR public.has_active_role('admin')
  );

COMMENT ON TABLE public.night_permits IS
  'A missing, expired, revoked, rejected or invalid permit blocks confirmation/start of a ride in the 22:00–06:00 Asia/Kolkata window. Only active traffic police may decide a permit through decide_night_permit.';
COMMENT ON TABLE public.qr_credentials IS
  'Opaque QR token hashes only; one active credential per driver. Regeneration revokes the prior active credential before creating the replacement.';
COMMENT ON FUNCTION public.decide_night_permit(uuid, uuid, text, text) IS
  'Service-role-only operation. The trusted backend must authenticate the officer and pass the verified profile id; the database confirms the active police role.';
COMMENT ON FUNCTION public.regenerate_driver_qr(uuid, bytea, timestamptz, uuid) IS
  'Service-role-only operation. The raw opaque token is generated/returned only by trusted backend code; this function stores its hash and atomically revokes any prior active credential for the verified driver.';
