-- Fails review if any row comes back. Proposal §5.1.
with allowlist(name) as (values
  ('instance_config'), ('profiles'), ('identity_keys'), ('devices'), ('push_tokens'),
  ('contacts'), ('invites'), ('content_shares'), ('notifications'), ('reports'),
  ('audit_log'), ('ai_grants'), ('retired_handles')
),
tables as (
  select c.oid, c.relname, c.relrowsecurity
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('r', 'p')
)
select relname as table_name, 'RLS is off' as problem from tables where not relrowsecurity
union all
select t.relname, 'RLS is on but no policy exists' from tables t
where not exists (select 1 from pg_policy p where p.polrelid = t.oid)
union all
-- Server configuration, audit events and retired names are written only by privileged code.
select t.relname, 'missing mutation policy' from tables t
where t.relname not in ('instance_config', 'audit_log', 'retired_handles')
  and not exists (select 1 from pg_policy p where p.polrelid = t.oid and p.polcmd in ('a', 'w', 'd', '*'))
union all
select t.relname, 'missing column: ' || req.col
from tables t
cross join (values ('owner_id'), ('visibility'), ('created_at'), ('updated_at')) req(col)
where t.relname not in (select name from allowlist)
  and not exists (
    select 1 from pg_attribute a
    where a.attrelid = t.oid and a.attname = req.col and not a.attisdropped
  )
union all
select t.relname, 'plaintext content column: ' || a.attname
from tables t
join pg_attribute a on a.attrelid = t.oid and a.attnum > 0 and not a.attisdropped
where t.relname not in (select name from allowlist)
  and a.attname in ('title', 'filename', 'file_name', 'name', 'body', 'content', 'caption', 'text', 'uri', 'did')
  -- A table that can only ever hold public rows may hold readable text: Social's public posts and
  -- comments (owner, 2026-11-17, issue 149). It must say so with a check pinning visibility to 'public'.
  and not exists (
    select 1 from pg_constraint k
    where k.conrelid = t.oid and k.contype = 'c'
      and pg_get_constraintdef(k.oid) ~ '^CHECK \(\(visibility = ''public''::(public\.)?visibility_t\)\)$'
  )
union all
select p.proname, 'anon can execute this function'
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'EXECUTE')
  -- The only signed-out access: published pages, public form links (owner, 2026-12-17;
  -- docs/publishing-spec.md) and public articles (2026-12-22). Each returns published fields alone.
  and p.oid::regprocedure::text not in ('public_article(text,uuid)', 'public_page(text)', 'public_form(text)', 'public_form_submit(text,jsonb,text,text)')
union all
-- Two-factor (docs/two-factor-security.md): a password alone must get nothing from an account that has it on.
select t.relname, 'missing the second-step policy: end the migration with select gate.guard_tables()'
from (select oid, relname from tables union all select 'storage.objects'::regclass, 'storage.objects') t
where not exists (
  select 1 from pg_policy p where p.polrelid = t.oid and p.polname = 'second_step' and not p.polpermissive
    and p.polcmd = '*' and p.polroles = array['authenticated'::regrole::oid]
)
union all
select 'authenticator', 'the Data API does not run gate.check_session before each request'
where not exists (
  select 1 from pg_db_role_setting s where s.setrole = 'authenticator'::regrole
    and 'pgrst.db_pre_request=gate.check_session' = any (s.setconfig)
)
order by 1, 2;
