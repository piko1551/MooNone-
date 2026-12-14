-- Read-only production security audit. No data or permissions are changed.
select n.nspname as schema_name,c.relname,c.relrowsecurity,c.relforcerowsecurity,
has_table_privilege('anon',c.oid,'SELECT') as anon_select,
has_table_privilege('anon',c.oid,'INSERT') as anon_insert,
has_table_privilege('anon',c.oid,'UPDATE') as anon_update,
has_table_privilege('anon',c.oid,'DELETE') as anon_delete
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in ('reservations','reward_records','store_sales','admins','therapists','schedule','coupons','public_busy','public_schedule','public_therapists','public_diary')
order by c.relname;
select schemaname,tablename,policyname,roles,cmd,qual,with_check from pg_policies where schemaname='public' order by tablename,policyname;
select p.proname,pg_get_function_identity_arguments(p.oid) as arguments,p.prosecdef,has_function_privilege('anon',p.oid,'EXECUTE') as anon_execute,has_function_privilege('authenticated',p.oid,'EXECUTE') as authenticated_execute from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' order by p.proname,arguments;
select viewname,definition from pg_views where schemaname='public' order by viewname;
