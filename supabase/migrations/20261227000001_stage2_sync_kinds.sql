-- Stage 2 (Ruling E): sealed sync for data that previously lived on one phone only.
-- No new tables: existing content_objects rules (owner_id, visibility, RLS, mutation policy) apply.
-- Older app versions skip unknown content_kind_t values in SupabaseSyncRemote.list().
alter type public.content_kind_t add value if not exists 'hike';
alter type public.content_kind_t add value if not exists 'hike_trail';
alter type public.content_kind_t add value if not exists 'hike_groups';
alter type public.content_kind_t add value if not exists 'hike_template';
alter type public.content_kind_t add value if not exists 'doc_version';
alter type public.content_kind_t add value if not exists 'doc_versions';
alter type public.content_kind_t add value if not exists 'calendar_alerts';
alter type public.content_kind_t add value if not exists 'clock_alarms';
alter type public.content_kind_t add value if not exists 'call_log';
alter type public.content_kind_t add value if not exists 'news_library';
alter type public.content_kind_t add value if not exists 'db_rules';
