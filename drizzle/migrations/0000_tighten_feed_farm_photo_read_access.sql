-- Helper: farms the calling user owns or is an active member of.
CREATE OR REPLACE FUNCTION public.my_farm_ids()
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT id FROM public.farms WHERE user_id = auth.uid()
  UNION
  SELECT farm_id FROM public.farm_members
  WHERE user_id = auth.uid() AND status = 'active'
$$;

REVOKE EXECUTE ON FUNCTION public.my_farm_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_farm_ids() TO authenticated, service_role;

CREATE INDEX IF NOT EXISTS timeline_updates_log_id_idx ON public.timeline_updates (log_id);
CREATE INDEX IF NOT EXISTS timeline_updates_image_urls_gin ON public.timeline_updates USING gin (image_urls);
CREATE INDEX IF NOT EXISTS plant_logs_farm_id_idx ON public.plant_logs (farm_id);

-- Posts: community feed is for signed-in members only.
DROP POLICY IF EXISTS "Updates viewable by everyone" ON public.timeline_updates;
CREATE POLICY "Members can read community posts"
ON public.timeline_updates FOR SELECT TO authenticated
USING (true);
REVOKE SELECT ON public.timeline_updates FROM anon;

-- Crops: owner, farm team, admins/moderators, or shared via a feed post.
DROP POLICY IF EXISTS "Plant logs viewable by everyone" ON public.plant_logs;
CREATE POLICY "Read own, team or shared plant logs"
ON public.plant_logs FOR SELECT TO authenticated
USING (
  user_id = (SELECT auth.uid())
  OR farm_id IN (SELECT public.my_farm_ids())
  OR (SELECT public.has_role((SELECT auth.uid()), 'admin'::public.app_role))
  OR (SELECT public.has_role((SELECT auth.uid()), 'moderator'::public.app_role))
  OR EXISTS (SELECT 1 FROM public.timeline_updates t WHERE t.log_id = plant_logs.id)
);
REVOKE SELECT ON public.plant_logs FROM anon;

-- Farms: owner, farm team, admins/moderators, or shared via a posted crop.
DROP POLICY IF EXISTS "Authenticated users can view farms" ON public.farms;
CREATE POLICY "Read own, team or shared farms"
ON public.farms FOR SELECT TO authenticated
USING (
  user_id = (SELECT auth.uid())
  OR id IN (SELECT public.my_farm_ids())
  OR (SELECT public.has_role((SELECT auth.uid()), 'admin'::public.app_role))
  OR (SELECT public.has_role((SELECT auth.uid()), 'moderator'::public.app_role))
  OR EXISTS (
    SELECT 1 FROM public.plant_logs l
    JOIN public.timeline_updates t ON t.log_id = l.id
    WHERE l.farm_id = farms.id
  )
);
REVOKE SELECT ON public.farms FROM anon;

-- Photos: own folder, attached to a feed post, visible plant-ID note, or admin/moderator.
DROP POLICY IF EXISTS "Authenticated read crop photos" ON storage.objects;
CREATE POLICY "Read own or shared crop photos"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'crop-photos'
  AND (
    (storage.foldername(name))[1] = (SELECT auth.uid())::text
    OR EXISTS (SELECT 1 FROM public.timeline_updates t WHERE t.image_urls @> ARRAY[objects.name])
    OR EXISTS (SELECT 1 FROM public.plant_identification_observations o WHERE o.image_path = objects.name)
    OR (SELECT public.has_role((SELECT auth.uid()), 'admin'::public.app_role))
    OR (SELECT public.has_role((SELECT auth.uid()), 'moderator'::public.app_role))
  )
);