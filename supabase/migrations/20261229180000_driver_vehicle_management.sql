-- PS-5 Migration 2: driver, vehicle, assignment history, and document metadata.
-- Verification/review writes are reserved for trusted server-side operations.
-- This migration does not create Storage buckets as public or expose public URLs.

CREATE TABLE public.drivers (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES public.profiles (id) ON DELETE RESTRICT,
  license_number text NOT NULL CHECK (pg_catalog.btrim(license_number) <> ''),
  license_state text,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'active', 'suspended', 'rejected', 'inactive')),
  police_reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  police_reviewed_at timestamptz,
  verified_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  verified_at timestamptz,
  suspended_at timestamptz,
  suspended_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  suspension_reason text,
  suspension_remarks text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT drivers_suspension_details_check CHECK (
    status <> 'suspended'
    OR (suspended_at IS NOT NULL AND suspension_reason IS NOT NULL)
  )
);

CREATE UNIQUE INDEX drivers_license_number_normalized_uidx
  ON public.drivers (pg_catalog.upper(pg_catalog.regexp_replace(pg_catalog.btrim(license_number), '[[:space:]]+', '', 'g')));
CREATE INDEX drivers_status_idx ON public.drivers (status);
CREATE INDEX drivers_police_reviewed_at_idx ON public.drivers (police_reviewed_at DESC)
  WHERE police_reviewed_at IS NOT NULL;

COMMENT ON COLUMN public.drivers.license_number IS
  'Sensitive identifier. Not selectable by ordinary clients; expose only through specifically authorized trusted operations.';
COMMENT ON COLUMN public.drivers.verified_by IS
  'Final verification actor. Under the approved role separation this is an administrator action, not police review.';
COMMENT ON COLUMN public.drivers.police_reviewed_by IS
  'Police review attribution only; police review does not itself approve or activate the driver.';

CREATE TABLE public.vehicles (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  submitted_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  registration_number text NOT NULL CHECK (pg_catalog.btrim(registration_number) <> ''),
  vehicle_type text NOT NULL DEFAULT 'auto_rickshaw',
  make_model text,
  capacity smallint CHECK (capacity IS NULL OR capacity > 0),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'active', 'suspended', 'rejected', 'retired')),
  police_reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  police_reviewed_at timestamptz,
  verified_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  verified_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE UNIQUE INDEX vehicles_registration_number_normalized_uidx
  ON public.vehicles (pg_catalog.upper(pg_catalog.regexp_replace(pg_catalog.btrim(registration_number), '[[:space:]]+', '', 'g')));
CREATE INDEX vehicles_status_idx ON public.vehicles (status);
CREATE INDEX vehicles_submitted_by_status_idx ON public.vehicles (submitted_by, status);
CREATE INDEX vehicles_police_reviewed_at_idx ON public.vehicles (police_reviewed_at DESC)
  WHERE police_reviewed_at IS NOT NULL;

COMMENT ON COLUMN public.vehicles.verified_by IS
  'Final verification actor. Under the approved role separation this is an administrator action, not police review.';
COMMENT ON COLUMN public.vehicles.police_reviewed_by IS
  'Police review attribution only; police review does not itself approve or activate the vehicle.';

CREATE TABLE public.vehicle_driver_assignments (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  driver_id uuid NOT NULL REFERENCES public.drivers (id) ON DELETE RESTRICT,
  vehicle_id uuid NOT NULL REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  assigned_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  assigned_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  unassigned_at timestamptz,
  unassigned_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT vehicle_assignment_end_after_start CHECK (
    unassigned_at IS NULL OR unassigned_at >= assigned_at
  )
);

CREATE UNIQUE INDEX vehicle_assignments_one_active_vehicle_per_driver_uidx
  ON public.vehicle_driver_assignments (driver_id)
  WHERE unassigned_at IS NULL;
CREATE UNIQUE INDEX vehicle_assignments_one_active_driver_per_vehicle_uidx
  ON public.vehicle_driver_assignments (vehicle_id)
  WHERE unassigned_at IS NULL;
CREATE INDEX vehicle_assignments_driver_history_idx
  ON public.vehicle_driver_assignments (driver_id, assigned_at DESC);
CREATE INDEX vehicle_assignments_vehicle_history_idx
  ON public.vehicle_driver_assignments (vehicle_id, assigned_at DESC);

CREATE TABLE public.driver_documents (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  driver_id uuid NOT NULL REFERENCES public.drivers (id) ON DELETE CASCADE,
  storage_bucket text NOT NULL DEFAULT 'driver-documents'
    CHECK (storage_bucket = 'driver-documents'),
  storage_path text NOT NULL,
  document_type text NOT NULL
    CHECK (document_type IN ('license', 'identity', 'address', 'other')),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'expired')),
  document_number_last4 text,
  expires_on date,
  reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT driver_document_last4_check CHECK (
    document_number_last4 IS NULL OR document_number_last4 ~ '^[0-9A-Za-z]{4}$'
  ),
  CONSTRAINT driver_document_review_pair_check CHECK (
    (reviewed_by IS NULL) = (reviewed_at IS NULL)
  ),
  CONSTRAINT driver_document_storage_path_check CHECK (
    storage_path <> '' AND storage_path !~ '(^/|(^|/)[.][.]?(/|$))'
  ),
  UNIQUE (storage_bucket, storage_path)
);

CREATE INDEX driver_documents_driver_status_idx ON public.driver_documents (driver_id, status);
CREATE INDEX driver_documents_expiry_idx ON public.driver_documents (expires_on)
  WHERE expires_on IS NOT NULL;

CREATE TABLE public.vehicle_documents (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  vehicle_id uuid NOT NULL REFERENCES public.vehicles (id) ON DELETE CASCADE,
  uploaded_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  storage_bucket text NOT NULL DEFAULT 'vehicle-documents'
    CHECK (storage_bucket = 'vehicle-documents'),
  storage_path text NOT NULL,
  document_type text NOT NULL
    CHECK (document_type IN ('registration', 'insurance', 'permit', 'fitness', 'pollution', 'other')),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'expired')),
  document_number_last4 text,
  expires_on date,
  reviewed_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT vehicle_document_last4_check CHECK (
    document_number_last4 IS NULL OR document_number_last4 ~ '^[0-9A-Za-z]{4}$'
  ),
  CONSTRAINT vehicle_document_review_pair_check CHECK (
    (reviewed_by IS NULL) = (reviewed_at IS NULL)
  ),
  CONSTRAINT vehicle_document_storage_path_check CHECK (
    storage_path <> '' AND storage_path !~ '(^/|(^|/)[.][.]?(/|$))'
  ),
  UNIQUE (storage_bucket, storage_path)
);

CREATE INDEX vehicle_documents_vehicle_status_idx ON public.vehicle_documents (vehicle_id, status);
CREATE INDEX vehicle_documents_uploader_idx ON public.vehicle_documents (uploaded_by, created_at DESC);
CREATE INDEX vehicle_documents_expiry_idx ON public.vehicle_documents (expires_on)
  WHERE expires_on IS NOT NULL;

-- Preserve review events instead of overwriting the latest review fields.
-- Police can record a review, but only trusted administrator operations may
-- change the base driver/vehicle verification status.
CREATE TABLE public.driver_review_history (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  driver_id uuid NOT NULL REFERENCES public.drivers (id) ON DELETE RESTRICT,
  reviewer_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  reviewer_role text NOT NULL CHECK (reviewer_role IN ('admin', 'police')),
  reviewed_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  review_remarks text
);
CREATE INDEX driver_review_history_driver_time_idx
  ON public.driver_review_history (driver_id, reviewed_at DESC);

CREATE TABLE public.vehicle_review_history (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  vehicle_id uuid NOT NULL REFERENCES public.vehicles (id) ON DELETE RESTRICT,
  reviewer_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  reviewer_role text NOT NULL CHECK (reviewer_role IN ('admin', 'police')),
  reviewed_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  review_remarks text
);
CREATE INDEX vehicle_review_history_vehicle_time_idx
  ON public.vehicle_review_history (vehicle_id, reviewed_at DESC);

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

CREATE TRIGGER drivers_set_updated_at
BEFORE UPDATE ON public.drivers
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER vehicles_set_updated_at
BEFORE UPDATE ON public.vehicles
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER driver_documents_set_updated_at
BEFORE UPDATE ON public.driver_documents
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER vehicle_documents_set_updated_at
BEFORE UPDATE ON public.vehicle_documents
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- `user_roles` has RLS and only exposes the caller's active role. These
-- policies grant staff row reads without granting role-table write access.
-- Migration 1 granted role identity columns. Add read access to revoked_at so
-- these policy predicates and clients' active-role filters can evaluate it;
-- RLS on user_roles still exposes only the caller's active row.
GRANT SELECT (revoked_at) ON public.user_roles TO authenticated;

ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicle_driver_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.driver_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicle_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.driver_review_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicle_review_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.drivers, public.vehicles,
  public.vehicle_driver_assignments, public.driver_documents,
  public.vehicle_documents, public.driver_review_history,
  public.vehicle_review_history FROM PUBLIC, anon, authenticated;

-- Drivers can view only safe driver columns for their own record. Police and
-- administrators receive only the listed operational/review columns. The
-- license number and suspension remarks remain server-only sensitive fields.
GRANT SELECT (id, user_id, license_state, status, police_reviewed_by,
  police_reviewed_at, verified_by, verified_at, suspended_at, created_at, updated_at)
  ON public.drivers TO authenticated;
GRANT INSERT (user_id, license_number, license_state)
  ON public.drivers TO authenticated;
GRANT UPDATE (license_number, license_state)
  ON public.drivers TO authenticated;
GRANT SELECT (id, submitted_by, registration_number, vehicle_type, make_model,
  capacity, status, police_reviewed_by, police_reviewed_at, verified_by,
  verified_at, created_at, updated_at)
  ON public.vehicles TO authenticated;
GRANT INSERT (submitted_by, registration_number, vehicle_type, make_model, capacity)
  ON public.vehicles TO authenticated;
GRANT UPDATE (registration_number, vehicle_type, make_model, capacity)
  ON public.vehicles TO authenticated;

GRANT SELECT ON public.vehicle_driver_assignments TO authenticated;
GRANT SELECT (id, driver_id, storage_bucket, storage_path, document_type,
  status, document_number_last4, expires_on, reviewed_by, reviewed_at,
  created_at, updated_at)
  ON public.driver_documents TO authenticated;
GRANT INSERT (driver_id, storage_bucket, storage_path, document_type,
  document_number_last4, expires_on)
  ON public.driver_documents TO authenticated;
GRANT SELECT (id, vehicle_id, uploaded_by, storage_bucket, storage_path,
  document_type, status, document_number_last4, expires_on, reviewed_by,
  reviewed_at, created_at, updated_at)
  ON public.vehicle_documents TO authenticated;
GRANT INSERT (vehicle_id, uploaded_by, storage_bucket, storage_path,
  document_type, document_number_last4, expires_on)
  ON public.vehicle_documents TO authenticated;
GRANT SELECT ON public.driver_review_history, public.vehicle_review_history TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.drivers, public.vehicles,
  public.vehicle_driver_assignments, public.driver_documents,
  public.vehicle_documents, public.driver_review_history,
  public.vehicle_review_history TO service_role;

CREATE POLICY drivers_select_owner ON public.drivers
  FOR SELECT TO authenticated USING (
    user_id = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
  );
CREATE POLICY drivers_select_police_admin ON public.drivers
  FOR SELECT TO authenticated USING (
    EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role IN ('police', 'admin')
        AND ur.revoked_at IS NULL
    )
  );
CREATE POLICY drivers_insert_self_pending ON public.drivers
  FOR INSERT TO authenticated WITH CHECK (
    user_id = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
  );
CREATE POLICY drivers_update_own_pending_details ON public.drivers
  FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()) AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL))
  WITH CHECK (user_id = (SELECT auth.uid()) AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL));

CREATE POLICY vehicles_select_submitter ON public.vehicles
  FOR SELECT TO authenticated USING (
    submitted_by = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
    OR EXISTS (
      SELECT 1
      FROM public.vehicle_driver_assignments a
      JOIN public.drivers d ON d.id = a.driver_id
      WHERE a.vehicle_id = vehicles.id AND d.user_id = (SELECT auth.uid())
    )
  );
CREATE POLICY vehicles_select_police_admin ON public.vehicles
  FOR SELECT TO authenticated USING (
    EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role IN ('police', 'admin')
        AND ur.revoked_at IS NULL
    )
  );
CREATE POLICY vehicles_insert_driver_self ON public.vehicles
  FOR INSERT TO authenticated WITH CHECK (
    submitted_by = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role = 'driver' AND ur.revoked_at IS NULL
    )
  );
CREATE POLICY vehicles_update_own_pending_details ON public.vehicles
  FOR UPDATE TO authenticated
  USING (submitted_by = (SELECT auth.uid()) AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL))
  WITH CHECK (submitted_by = (SELECT auth.uid()) AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL));

CREATE POLICY assignments_select_driver_history ON public.vehicle_driver_assignments
  FOR SELECT TO authenticated USING (
    EXISTS (
      SELECT 1 FROM public.drivers d
      WHERE d.id = vehicle_driver_assignments.driver_id AND d.user_id = (SELECT auth.uid())
        AND EXISTS (SELECT 1 FROM public.user_roles ur
          WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
    )
  );
CREATE POLICY assignments_select_police_active ON public.vehicle_driver_assignments
  FOR SELECT TO authenticated USING (
    unassigned_at IS NULL AND EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role = 'police' AND ur.revoked_at IS NULL
    )
  );
CREATE POLICY assignments_select_admin ON public.vehicle_driver_assignments
  FOR SELECT TO authenticated USING (
    EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid())
        AND ur.role = 'admin' AND ur.revoked_at IS NULL
    )
  );

CREATE POLICY driver_documents_select_owner ON public.driver_documents
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.drivers d
      WHERE d.id = driver_documents.driver_id AND d.user_id = (SELECT auth.uid()))
  );
CREATE POLICY driver_documents_select_admin ON public.driver_documents
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'admin' AND ur.revoked_at IS NULL)
  );
CREATE POLICY driver_documents_insert_owner ON public.driver_documents
  FOR INSERT TO authenticated WITH CHECK (
    status = 'pending' AND EXISTS (SELECT 1 FROM public.drivers d
      WHERE d.id = driver_documents.driver_id AND d.user_id = (SELECT auth.uid()))
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
  );

CREATE POLICY vehicle_documents_select_owner ON public.vehicle_documents
  FOR SELECT TO authenticated USING (
    uploaded_by = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
    AND EXISTS (SELECT 1 FROM public.vehicles v WHERE v.id = vehicle_documents.vehicle_id
      AND (v.submitted_by = (SELECT auth.uid()) OR EXISTS (
        SELECT 1 FROM public.vehicle_driver_assignments a
        JOIN public.drivers d ON d.id = a.driver_id
        WHERE a.vehicle_id = v.id AND d.user_id = (SELECT auth.uid())
      )))
  );
CREATE POLICY vehicle_documents_select_admin ON public.vehicle_documents
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'admin' AND ur.revoked_at IS NULL)
  );
CREATE POLICY vehicle_documents_insert_owner ON public.vehicle_documents
  FOR INSERT TO authenticated WITH CHECK (
    uploaded_by = (SELECT auth.uid()) AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'driver' AND ur.revoked_at IS NULL)
    AND EXISTS (SELECT 1 FROM public.vehicles v WHERE v.id = vehicle_documents.vehicle_id
      AND (v.submitted_by = (SELECT auth.uid()) OR EXISTS (
        SELECT 1 FROM public.vehicle_driver_assignments a
        JOIN public.drivers d ON d.id = a.driver_id
        WHERE a.vehicle_id = v.id AND d.user_id = (SELECT auth.uid())
      )))
  );

CREATE POLICY driver_reviews_select_staff ON public.driver_review_history
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role IN ('police', 'admin') AND ur.revoked_at IS NULL)
  );
CREATE POLICY vehicle_reviews_select_staff ON public.vehicle_review_history
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = (SELECT auth.uid()) AND ur.role IN ('police', 'admin') AND ur.revoked_at IS NULL)
  );

-- No ordinary authenticated INSERT/UPDATE/DELETE policies exist for review
-- history, assignment history, or verification/suspension fields. Police can
-- read the permitted operational columns and review history, but cannot
-- directly approve/activate, suspend, assign, or review through table writes.
-- Administrator decisions and all writes are performed by trusted backend
-- operations that validate the caller's active role and append audit records.

-- Private Storage buckets. Existing same-named buckets are forced private.
INSERT INTO storage.buckets (id, name, public)
VALUES ('driver-documents', 'driver-documents', false)
ON CONFLICT (id) DO UPDATE SET public = false;

INSERT INTO storage.buckets (id, name, public)
VALUES ('vehicle-documents', 'vehicle-documents', false)
ON CONFLICT (id) DO UPDATE SET public = false;

CREATE POLICY driver_documents_object_read_owner_or_admin
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'driver-documents'
    AND EXISTS (
      SELECT 1 FROM public.driver_documents dd
      JOIN public.drivers d ON d.id = dd.driver_id
      WHERE dd.storage_bucket = storage.objects.bucket_id
        AND dd.storage_path = storage.objects.name
        AND (d.user_id = (SELECT auth.uid()) OR EXISTS (
          SELECT 1 FROM public.user_roles ur
          WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'admin' AND ur.revoked_at IS NULL
        ))
    )
  );
CREATE POLICY driver_documents_object_insert_owner
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'driver-documents'
    AND EXISTS (
      SELECT 1 FROM public.driver_documents dd
      JOIN public.drivers d ON d.id = dd.driver_id
      WHERE dd.storage_bucket = storage.objects.bucket_id
        AND dd.storage_path = storage.objects.name
        AND dd.status = 'pending'
        AND d.user_id = (SELECT auth.uid())
    )
  );
CREATE POLICY driver_documents_object_delete_owner_pending
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'driver-documents'
    AND EXISTS (
      SELECT 1 FROM public.driver_documents dd
      JOIN public.drivers d ON d.id = dd.driver_id
      WHERE dd.storage_bucket = storage.objects.bucket_id
        AND dd.storage_path = storage.objects.name
        AND dd.status IN ('pending', 'rejected')
        AND d.user_id = (SELECT auth.uid())
    )
  );

CREATE POLICY vehicle_documents_object_read_owner_or_admin
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'vehicle-documents'
    AND EXISTS (
      SELECT 1 FROM public.vehicle_documents vd
      WHERE vd.storage_bucket = storage.objects.bucket_id
        AND vd.storage_path = storage.objects.name
        AND (vd.uploaded_by = (SELECT auth.uid()) OR EXISTS (
          SELECT 1 FROM public.user_roles ur
          WHERE ur.user_id = (SELECT auth.uid()) AND ur.role = 'admin' AND ur.revoked_at IS NULL
        ))
    )
  );
CREATE POLICY vehicle_documents_object_insert_owner
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'vehicle-documents'
    AND EXISTS (
      SELECT 1 FROM public.vehicle_documents vd
      WHERE vd.storage_bucket = storage.objects.bucket_id
        AND vd.storage_path = storage.objects.name
        AND vd.status = 'pending'
        AND vd.uploaded_by = (SELECT auth.uid())
    )
  );
CREATE POLICY vehicle_documents_object_delete_owner_pending
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'vehicle-documents'
    AND EXISTS (
      SELECT 1 FROM public.vehicle_documents vd
      WHERE vd.storage_bucket = storage.objects.bucket_id
        AND vd.storage_path = storage.objects.name
        AND vd.status IN ('pending', 'rejected')
        AND vd.uploaded_by = (SELECT auth.uid())
    )
  );

-- No UPDATE policies are created for Storage objects. Client upsert/overwrite
-- is intentionally unavailable; replacement requires a new authorized object.
