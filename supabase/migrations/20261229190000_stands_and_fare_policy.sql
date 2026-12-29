-- PS-5 Migration 3: auto stands and versioned district-wide fare policy.

CREATE OR REPLACE FUNCTION public.has_active_role(required_role text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT required_role IN ('admin', 'police', 'driver', 'passenger')
    AND EXISTS (
      SELECT 1
      FROM public.user_roles AS ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role = required_role
        AND ur.revoked_at IS NULL
    );
$function$;

REVOKE ALL ON FUNCTION public.has_active_role(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_active_role(text) TO authenticated, service_role;

CREATE TABLE public.auto_stands (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  name text NOT NULL CHECK (pg_catalog.btrim(name) <> ''),
  code text NOT NULL CHECK (pg_catalog.btrim(code) <> ''),
  address text,
  latitude numeric(9,6),
  longitude numeric(9,6),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive')),
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK ((latitude IS NULL) = (longitude IS NULL)),
  CHECK (latitude IS NULL OR latitude BETWEEN -90 AND 90),
  CHECK (longitude IS NULL OR longitude BETWEEN -180 AND 180)
);
CREATE UNIQUE INDEX auto_stands_code_normalized_uidx
  ON public.auto_stands (pg_catalog.upper(pg_catalog.btrim(code)));
CREATE INDEX auto_stands_status_idx ON public.auto_stands (status);

CREATE TABLE public.fare_rules (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  policy_version integer NOT NULL UNIQUE CHECK (policy_version > 0),
  policy_scope text NOT NULL DEFAULT 'district' CHECK (policy_scope = 'district'),
  base_fare numeric(12,2) NOT NULL CHECK (base_fare >= 0),
  included_distance_km numeric NOT NULL CHECK (included_distance_km > 0),
  night_surcharge_percent numeric(5,2) NOT NULL CHECK (night_surcharge_percent >= 0),
  night_window_start time NOT NULL,
  night_window_end time NOT NULL,
  timezone text NOT NULL CHECK (timezone = 'Asia/Kolkata'),
  max_route_distance_km numeric NOT NULL CHECK (max_route_distance_km > 0),
  currency char(3) NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  effective_from timestamptz NOT NULL,
  effective_until timestamptz,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'proposed', 'active', 'retired')),
  authority_approval_reference text,
  authority_approved_at timestamptz,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CHECK (effective_until IS NULL OR effective_until > effective_from),
  CHECK ((authority_approval_reference IS NULL) = (authority_approved_at IS NULL)),
  CHECK (status <> 'active' OR authority_approval_reference IS NOT NULL)
);
CREATE UNIQUE INDEX fare_rules_one_active_policy_uidx
  ON public.fare_rules (policy_scope) WHERE status = 'active';
CREATE INDEX fare_rules_status_effective_idx
  ON public.fare_rules (status, effective_from DESC);

CREATE OR REPLACE FUNCTION public.protect_fare_rule_version()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF OLD.status <> 'draft' AND (
    NEW.policy_version IS DISTINCT FROM OLD.policy_version
    OR NEW.policy_scope IS DISTINCT FROM OLD.policy_scope
    OR NEW.base_fare IS DISTINCT FROM OLD.base_fare
    OR NEW.included_distance_km IS DISTINCT FROM OLD.included_distance_km
    OR NEW.night_surcharge_percent IS DISTINCT FROM OLD.night_surcharge_percent
    OR NEW.night_window_start IS DISTINCT FROM OLD.night_window_start
    OR NEW.night_window_end IS DISTINCT FROM OLD.night_window_end
    OR NEW.timezone IS DISTINCT FROM OLD.timezone
    OR NEW.max_route_distance_km IS DISTINCT FROM OLD.max_route_distance_km
    OR NEW.currency IS DISTINCT FROM OLD.currency
    OR NEW.effective_from IS DISTINCT FROM OLD.effective_from
  ) THEN
    RAISE EXCEPTION 'A proposed or activated fare-rule version is immutable; create a new version';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.protect_fare_rule_version() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER fare_rules_version_immutable BEFORE UPDATE ON public.fare_rules
FOR EACH ROW EXECUTE FUNCTION public.protect_fare_rule_version();

CREATE OR REPLACE FUNCTION public.calculate_ps5_fare(
  p_fare_rule_id uuid,
  p_actual_road_distance_km numeric,
  p_ride_started_at timestamptz
)
RETURNS TABLE (
  fare_rule_id uuid,
  policy_version integer,
  route_distance_km numeric,
  ride_started_at timestamptz,
  night_surcharge_applied boolean,
  base_amount_full_precision numeric,
  surcharge_amount_full_precision numeric,
  final_amount numeric(12,2),
  currency char(3)
)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_rule public.fare_rules%ROWTYPE;
  v_base numeric;
  v_surcharge numeric;
  v_is_night boolean;
BEGIN
  IF p_actual_road_distance_km IS NULL OR p_actual_road_distance_km <= 0
     OR p_actual_road_distance_km > 10 THEN
    RAISE EXCEPTION 'Route distance must be greater than zero and no more than 10 km';
  END IF;
  IF p_ride_started_at IS NULL THEN
    RAISE EXCEPTION 'Trusted ride start timestamp is required';
  END IF;

  SELECT r.* INTO v_rule
  FROM public.fare_rules AS r
  WHERE r.id = p_fare_rule_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fare policy version referenced by this booking was not found';
  END IF;

  v_base := CASE
    WHEN p_actual_road_distance_km <= v_rule.included_distance_km THEN v_rule.base_fare
    ELSE v_rule.base_fare
      + ((p_actual_road_distance_km - v_rule.included_distance_km)
         * v_rule.base_fare / v_rule.included_distance_km)
  END;
  v_is_night := ((p_ride_started_at AT TIME ZONE v_rule.timezone)::time >= v_rule.night_window_start)
    OR ((p_ride_started_at AT TIME ZONE v_rule.timezone)::time < v_rule.night_window_end);
  v_surcharge := CASE WHEN v_is_night
    THEN v_base * v_rule.night_surcharge_percent / 100
    ELSE 0::numeric
  END;

  RETURN QUERY SELECT v_rule.id, v_rule.policy_version, p_actual_road_distance_km,
    p_ride_started_at, v_is_night, v_base, v_surcharge,
    pg_catalog.round(v_base + v_surcharge, 2), v_rule.currency;
END;
$function$;
REVOKE ALL ON FUNCTION public.calculate_ps5_fare(uuid, numeric, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.calculate_ps5_fare(uuid, numeric, timestamptz) TO service_role;

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.set_updated_at() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER auto_stands_set_updated_at BEFORE UPDATE ON public.auto_stands
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER fare_rules_set_updated_at BEFORE UPDATE ON public.fare_rules
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.auto_stands ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fare_rules ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.auto_stands, public.fare_rules FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, name, code, address, latitude, longitude, status, created_at, updated_at)
  ON public.auto_stands TO authenticated;
GRANT SELECT (id, policy_version, policy_scope, base_fare, included_distance_km,
  night_surcharge_percent, night_window_start, night_window_end, timezone,
  max_route_distance_km, currency, effective_from, effective_until, status)
  ON public.fare_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.auto_stands, public.fare_rules TO service_role;

CREATE POLICY auto_stands_read_active ON public.auto_stands
  FOR SELECT TO authenticated USING (status = 'active');
CREATE POLICY auto_stands_read_admin ON public.auto_stands
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));
CREATE POLICY fare_rules_read_active ON public.fare_rules
  FOR SELECT TO authenticated USING (
    status = 'active'
    AND effective_from <= pg_catalog.now()
    AND (effective_until IS NULL OR effective_until > pg_catalog.now())
  );
CREATE POLICY fare_rules_read_admin ON public.fare_rules
  FOR SELECT TO authenticated USING (public.has_active_role('admin'));

COMMENT ON TABLE public.fare_rules IS
  'District-wide versioned INR fare policies. Admins may propose changes; an authorised transport-authority approval process must approve before trusted activation. No approval authority or public deployment permission is created here.';
COMMENT ON COLUMN public.fare_rules.included_distance_km IS
  'Approved initial value is 1.5 km. Fare calculation retains full NUMERIC precision and rounds only the final amount to two decimals.';
COMMENT ON COLUMN public.fare_rules.max_route_distance_km IS
  'Approved maximum is 10 km of actual road route distance; trusted backend must reject greater routes.';
COMMENT ON FUNCTION public.calculate_ps5_fare(uuid, numeric, timestamptz) IS
  'Service-role-only calculation over a specific fare-rule version. The caller must select an active approved policy at booking creation and preserve that rule id/version for the booking; later retirement does not alter an existing booking snapshot.';
