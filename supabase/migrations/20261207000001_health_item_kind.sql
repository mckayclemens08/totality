-- One of Health's own things (issue 304): a workout, a routine, a day's food, a saved food or exercise, or
-- the goals. One row each, with everything sealed in meta_cipher and no storage_key, all under the one kind
-- so the server can't tell a meal from a workout. No new table: the existing content_objects rules
-- (owner_id, visibility, RLS, mutation policy) apply. Apple Health's own numbers never become a row.
-- Older app versions skip kinds they don't know.
alter type public.content_kind_t add value if not exists 'health_item';
