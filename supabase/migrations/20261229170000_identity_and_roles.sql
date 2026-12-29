-- PS-5 identity and role foundation.
-- This migration intentionally does not seed an administrator or assign any roles.
-- First-admin bootstrap remains subject to the approved trusted operator procedure.

CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  display_name text NOT NULL,
  phone text,
  email text,
  avatar_path text,
  account_status text NOT NULL DEFAULT 'active'
    CHECK (account_status IN ('pending', 'active', 'suspended', 'closed')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

COMMENT ON TABLE public.profiles IS
  'Application profile keyed by auth.users.id. Profile provisioning must use a trusted signup flow; no role is implied by profile creation.';
COMMENT ON COLUMN public.profiles.email IS
  'Optional trusted copy for display/contact; Supabase Auth remains authoritative.';

CREATE OR REPLACE FUNCTION public.set_profiles_updated_at()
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

REVOKE ALL ON FUNCTION public.set_profiles_updated_at() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS profiles_set_updated_at ON public.profiles;
CREATE TRIGGER profiles_set_updated_at
BEFORE UPDATE ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION public.set_profiles_updated_at();

CREATE TABLE IF NOT EXISTS public.user_roles (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  role text NOT NULL
    CHECK (role IN ('admin', 'police', 'driver', 'passenger')),
  granted_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  granted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  revoked_at timestamptz,
  revoked_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);

COMMENT ON TABLE public.user_roles IS
  'Canonical role assignment history. Authenticated clients have no write privileges; assignments and revocations require a trusted audited server-side operation.';
COMMENT ON COLUMN public.user_roles.role IS
  'Canonical roles shared by PostgreSQL, React, and Flutter: admin, police, driver, passenger.';

CREATE UNIQUE INDEX IF NOT EXISTS user_roles_one_active_role_per_user_idx
  ON public.user_roles (user_id)
  WHERE revoked_at IS NULL;

CREATE INDEX IF NOT EXISTS user_roles_active_role_lookup_idx
  ON public.user_roles (role)
  WHERE revoked_at IS NULL;

CREATE INDEX IF NOT EXISTS user_roles_history_lookup_idx
  ON public.user_roles (user_id, granted_at DESC);

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

-- Profiles: users can see their own permitted profile fields and create/update
-- only their own public-facing fields. account_status and email cannot be
-- written by ordinary authenticated clients.
REVOKE ALL ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.profiles TO authenticated;
GRANT INSERT (id, display_name, phone, avatar_path)
  ON TABLE public.profiles TO authenticated;
GRANT UPDATE (display_name, phone, avatar_path)
  ON TABLE public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON TABLE public.profiles TO service_role;

DROP POLICY IF EXISTS profiles_select_own ON public.profiles;
CREATE POLICY profiles_select_own
  ON public.profiles
  FOR SELECT
  TO authenticated
  USING (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS profiles_insert_own ON public.profiles;
CREATE POLICY profiles_insert_own
  ON public.profiles
  FOR INSERT
  TO authenticated
  WITH CHECK (id = (SELECT auth.uid()));

DROP POLICY IF EXISTS profiles_update_own ON public.profiles;
CREATE POLICY profiles_update_own
  ON public.profiles
  FOR UPDATE
  TO authenticated
  USING (id = (SELECT auth.uid()))
  WITH CHECK (id = (SELECT auth.uid()));

-- Role visibility is read-only and limited to the caller's current active row.
-- No INSERT/UPDATE/DELETE policy or authenticated table privilege is provided.
REVOKE ALL ON TABLE public.user_roles FROM PUBLIC, anon, authenticated;
GRANT SELECT (user_id, role, granted_at)
  ON TABLE public.user_roles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON TABLE public.user_roles TO service_role;

DROP POLICY IF EXISTS user_roles_select_own_active ON public.user_roles;
CREATE POLICY user_roles_select_own_active
  ON public.user_roles
  FOR SELECT
  TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    AND revoked_at IS NULL
  );

-- Cross-device session invalidation on role changes is a required integration
-- behavior. Updating user_roles alone does NOT revoke Supabase Auth sessions.
-- A future trusted role-management operation must explicitly invalidate every
-- affected session or enforce an equivalent centrally checked auth version.

-- This migration defines no role-management RPC and inserts no bootstrap role.
-- The exact first-admin verification and operator procedure remain pending
-- design approval. Service-role credentials must remain server-side only.
