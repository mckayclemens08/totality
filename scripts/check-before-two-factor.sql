-- Run before 20261223220000_two_factor.sql (docs/two-factor-security.md). It only reads. From that migration on,
-- every signed-in request needs a token that names a live session, so this checks that real ones do.
--
-- First sign in to the website with a test account, leave it open and unlocked for a minute, then run this within
-- ten. The website's check-in records the session its own token names, so no token has to be copied anywhere.
-- Go on only if every row says ok.
select 'live sessions' as what, count(*) as how_many, count(distinct user_id) as accounts,
  case when count(*) > 0 then 'ok' else 'STOP: everyone signed in would be refused' end as result
from auth.sessions
union all
select 'real tokens seen in the last ten minutes that name a live session',
  count(s.id), count(distinct s.user_id),
  case when count(s.id) > 0 then 'ok' else 'STOP: no real token has been checked' end
from public.web_browsers b
left join auth.sessions s on s.id = b.session_id and s.user_id = b.owner_id
where b.last_seen_at > now() - interval '10 minutes' and b.removed_at is null
union all
select 'request check already set by something else', count(*), 0,
  case when count(*) = 0 then 'ok' else 'STOP: write down the old setting first; the migration would replace it' end
from pg_db_role_setting d, unnest(d.setconfig) c
where d.setrole in (0, 'authenticator'::regrole) and c like 'pgrst.db_pre_request=%'
  and c <> 'pgrst.db_pre_request=gate.check_session';
