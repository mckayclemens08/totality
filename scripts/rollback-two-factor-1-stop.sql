-- Turns the two-factor checks off in the database (docs/two-factor-security.md, "Taking it back"). Run this first, by
-- hand. It's safe to run twice, and it deletes nothing.
-- After this a password alone reaches the data of accounts that have two-factor on.
begin;

-- The checks let everyone through from this moment, even while the Data API still calls them. The header shows
-- whether it still does.
create or replace function gate.session_ok() returns boolean
language sql stable security definer set search_path = '' as $$ select true $$;
create or replace function gate.check_session() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  perform set_config('response.headers', '[{"X-Second-Step-Check": "still called"}]', true);
end $$;

-- Nothing set this before two-factor (scripts/check-before-two-factor.sql checks), so there's no older value to
-- put back.
alter role authenticator reset pgrst.db_pre_request;
commit;

notify pgrst, 'reload config';
notify pgrst, 'reload schema';

-- One row, saying ok.
select case when exists (
  select 1 from pg_db_role_setting d, unnest(d.setconfig) c
  where d.setrole = 'authenticator'::regrole and c like 'pgrst.db_pre_request=%'
) then 'STOP: the setting is still there' else 'ok: now check real requests, as the document says' end as result;
