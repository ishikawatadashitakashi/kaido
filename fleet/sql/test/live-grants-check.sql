-- Read-only. Paste into the Supabase SQL editor AFTER running 0021-0029. Changes nothing.
-- Each row it returns is something the public (anon) key can reach that it should not. Expect: 0 rows
-- (only job_eta and rate_by_token are meant for the public page). Send me any rows it shows.
select 'function' as what, p.oid::regprocedure::text as name
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.prokind = 'f' and p.prorettype <> 'trigger'::regtype
   and has_function_privilege('anon', p.oid, 'execute')
   and p.proname not in ('job_eta', 'rate_by_token')
   and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
union all
select 'table', c.relname
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind in ('r', 'v', 'm')
   and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
   and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('anon', c.oid, 'insert')
     or has_table_privilege('anon', c.oid, 'update') or has_table_privilege('anon', c.oid, 'delete'))
order by 1, 2;
