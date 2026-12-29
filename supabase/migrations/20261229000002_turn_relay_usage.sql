-- Infrastructure counters only. No account, device or call identifiers.
-- A trusted metering job must supply a fresh UTC month-to-date measurement
-- and reset reserved_bytes atomically with each reconciled measurement.
-- Until that feed is installed the endpoint cannot issue a pass.
create table if not exists private.turn_relay_usage (
    month_key text primary key,
    measured_bytes bigint not null check (measured_bytes >= 0),
    measured_at timestamptz not null,
    reserved_bytes bigint not null default 0 check (reserved_bytes >= 0)
);
alter table private.turn_relay_usage enable row level security;
revoke all on private.turn_relay_usage from public, anon, authenticated;
grant select, insert, update on private.turn_relay_usage to service_role;

-- PostgREST exposes the RPC through public, while only service_role can execute it.
create or replace function public.turn_usage_check_and_record(
    p_month_key text, p_cap_bytes bigint, p_bytes_per_pass bigint
) returns table(allowed boolean)
language plpgsql security invoker set search_path = ''
as $$
declare
    usage_row private.turn_relay_usage%rowtype;
begin
    if p_month_key is distinct from to_char(now() at time zone 'UTC', 'YYYY-MM')
       or coalesce(p_bytes_per_pass, 0) <= 0 or coalesce(p_cap_bytes, 0) <= 0 then
        return;
    end if;
    select * into usage_row from private.turn_relay_usage
        where month_key = p_month_key for update;
    if not found or usage_row.measured_at not between now() - interval '5 minutes' and now()
       or to_char(usage_row.measured_at at time zone 'UTC', 'YYYY-MM') <> p_month_key then
        return;
    end if;
    if usage_row.measured_bytes + usage_row.reserved_bytes + p_bytes_per_pass > least(p_cap_bytes, 900000000000) then
        return query select false;
        return;
    end if;
    update private.turn_relay_usage set reserved_bytes = reserved_bytes + p_bytes_per_pass
        where month_key = p_month_key;
    return query select true;
end;
$$;
revoke all on function public.turn_usage_check_and_record(text, bigint, bigint) from public, anon, authenticated;
grant execute on function public.turn_usage_check_and_record(text, bigint, bigint) to service_role;
