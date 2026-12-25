-- Removes what 20261223220000_two_factor.sql added (docs/two-factor-security.md, "Taking it back"). Only after
-- rollback-two-factor-1-stop.sql, and only once real requests no longer carry X-Second-Step-Check: a Data API that
-- still calls gate.check_session would fail every request, signed out ones too.
begin;

do $$
begin
  if exists (
    select 1 from pg_db_role_setting d, unnest(d.setconfig) c
    where d.setrole = 'authenticator'::regrole and c like 'pgrst.db_pre_request=gate.%'
  ) then raise exception 'the Data API is still set to call the check: run rollback-two-factor-1-stop.sql first'; end if;
  -- Their recovery keys are removed below, so losing their codes would lock them out.
  if exists (select 1 from auth.mfa_factors where status = 'verified') then
    raise exception 'some accounts still have two-factor on: they have to turn it off first';
  end if;
end $$;

-- The policies use the functions, so they go first.
do $$
declare t regclass;
begin
  for t in select p.polrelid::regclass from pg_policy p where p.polname = 'second_step' loop
    execute format('drop policy second_step on %s', t);
  end loop;
end $$;

drop function public.two_factor_reset_finish(uuid, uuid);
drop function public.two_factor_reset_end_others(uuid, uuid);
drop function public.two_factor_reset_take(uuid, uuid);
drop function public.two_factor_reset_begin(uuid, uuid);
drop function public.two_factor_ready();
drop function public.set_two_factor_reset_key(text);
drop function public.two_factor_reset_key();
drop function private.working_reset_key(uuid);
drop function private.confirmed_factors(uuid);
drop table private.two_factor_challenges;
drop table private.two_factor_resets;
drop function gate.guard_tables();
drop function gate.check_session();
drop function gate.session_ok();
-- Without cascade, so this fails, and undoes all of the above, if anything newer uses it.
drop schema gate;
commit;

notify pgrst, 'reload schema';

-- One row, saying ok.
select case when to_regnamespace('gate') is null and not exists (select 1 from pg_policy where polname = 'second_step')
  then 'ok: now check real requests again' else 'STOP: something is left' end as result;
