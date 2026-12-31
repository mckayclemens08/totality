-- One line for each table: its name and how many rows it holds. Run on the live database right after a
-- night's copy, and by check-accounts.sh on the restored one.
select n.nspname || '.' || c.relname || ' ' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r' and n.nspname in ('public', 'private', 'auth', 'storage')
order by 1;
