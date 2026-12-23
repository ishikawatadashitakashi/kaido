-- Kaidō Fleet SQL tests: every check is an assertion. psql exits non-zero if any fails.
-- Run on a fresh database after run.sh has loaded the migrations.
\set ON_ERROR_STOP 1
\pset pager off
set client_min_messages = warning;

create temp table r (n serial, name text, ok boolean, detail text);
grant all on r to public; grant all on sequence r_n_seq to public;
create function pg_temp.ok(name text, cond boolean, detail text default null) returns void language sql as
  $$ insert into r (name, ok, detail) values (name, coalesce(cond, false), detail) $$;
-- true when the statement raises
create function pg_temp.fails(q text) returns boolean language plpgsql as
  $$ begin execute q; return false; exception when others then return true; end $$;
create function pg_temp.val(q text) returns text language plpgsql as
  $$ declare v text; begin execute q into v; return v; exception when others then return 'ERROR: ' || sqlerrm; end $$;
-- run a write; 'ok' or the error text (the write is kept when it succeeds)
create function pg_temp.run(q text) returns text language plpgsql as
  $$ begin execute q; return 'ok'; exception when others then return 'ERROR: ' || sqlerrm; end $$;
create function pg_temp.as_user(u text, fresh boolean default true) returns void language sql as $$
  select set_config('request.jwt.claim.sub', u, false),
         set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'amr',
           case when fresh then json_build_array(json_build_object('method','password','timestamp', extract(epoch from now())::int)) else '[]'::json end)::text, false) $$;

-- Users: A = admin of company A, B = driver of A, C = admin of company C, D = driver of C, E = newcomer
\set A '''aaaaaaaa-0000-0000-0000-00000000000a'''
\set B '''aaaaaaaa-0000-0000-0000-00000000000b'''
\set C '''aaaaaaaa-0000-0000-0000-00000000000c'''
\set D '''aaaaaaaa-0000-0000-0000-00000000000d'''
\set E '''aaaaaaaa-0000-0000-0000-00000000000e'''

-- ================= fixtures (through the real RPCs) =================
select pg_temp.as_user(:A); set role authenticated;
select create_company('Aサービス', '佐藤一郎') as coa \gset
select create_invite('鈴木 次郎') as inv_b \gset
select import_vehicles('[{"row":2,"name":"1号車"},{"row":3,"name":"2号車"}]') is not null;
select import_sites('[{"row":2,"name":"ホテルA","code":"S1","lat":35.62,"lng":139.73}]') is not null;
reset role;
select pg_temp.as_user(:B); set role authenticated;
select join_company(:'inv_b', '鈴木 次郎') is not null;
reset role;
select pg_temp.as_user(:C); set role authenticated;
select create_company('Cサービス', '高橋 三郎') as coc \gset
select create_invite('田中 四郎') as inv_d \gset
select import_vehicles('[{"row":2,"name":"9号車"}]') is not null;
select import_sites('[{"row":2,"name":"店C","lat":35.6,"lng":139.7}]') is not null;
reset role;
select pg_temp.as_user(:D); set role authenticated;
select join_company(:'inv_d', '田中 四郎') is not null;
reset role;

-- company A data, made as postgres (seeding mode skips the time and detector guards only)
set fleet.seeding = 'on';
insert into detectors (company_id, name, kind) values (:'coa', 'A事務所', 'office');
select id as deta from detectors where company_id = :'coa' \gset
select id as vana from vehicles where company_id = :'coa' order by name limit 1 \gset
select id as vanc from vehicles where company_id = :'coc' limit 1 \gset
select id as loca from locations where company_id = :'coa' limit 1 \gset
select (date_trunc('week', now() at time zone 'Asia/Tokyo')::date - 7) as lmon \gset
insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, detector_id, created_at)
select :'coa', :'vana', :B, 'pre', ((:'lmon'::date + i)::timestamp at time zone 'Asia/Tokyo') + interval '8 hours', 0, :'deta', now() - interval '1 day'
from generate_series(0, 2) i;
insert into alerts (company_id, kind, title, body, driver_id) values (:'coa', 'inspection', 'x', 'y', :B);
set fleet.seeding = 'off';
select id as chka from checks where company_id = :'coa' limit 1 \gset
select pg_temp.as_user(:A); set role authenticated;
select create_job(:'loca', 'repair', '製氷機の修理', 'emergency') as joba \gset
select share_job(:'joba') as toka \gset
select create_job(:'loca', 'inspection', '定期点検') as joba2 \gset
select share_job(:'joba2') as toka2 \gset
reset role;

-- ================= 1. cross-company isolation =================
select pg_temp.as_user(:C); set role authenticated;
select pg_temp.ok('C sees no A checks',    (select count(*) from checks    where company_id = :'coa') = 0);
select pg_temp.ok('C sees no A jobs',      (select count(*) from jobs      where company_id = :'coa') = 0);
select pg_temp.ok('C sees no A locations', (select count(*) from locations where company_id = :'coa') = 0);
select pg_temp.ok('C sees no A members',   (select count(*) from members   where company_id = :'coa') = 0);
select pg_temp.ok('C sees no A alerts',    (select count(*) from alerts    where company_id = :'coa') = 0);
select pg_temp.ok('C sees no A vehicles',  (select count(*) from vehicles  where company_id = :'coa') = 0);
select pg_temp.ok('C record_book has no A rows', (select count(*) from record_book(:'lmon'::date)) = 0);
select pg_temp.ok('C correct_rating on A job refused', pg_temp.fails(format('select correct_rating(%L, 1, %L)', :'joba', 'x')));
select pg_temp.ok('C assign_job A job refused', pg_temp.fails(format('select assign_job(%L, %L)', :'joba', :'vanc'))
                                                   or (select status from jobs where id = :'joba') is distinct from 'assigned');
select pg_temp.ok('C share_job on A job refused', pg_temp.fails(format('select share_job(%L)', :'joba')));
select pg_temp.ok('C office_check with A ids refused', pg_temp.fails(format(
  'select office_check(%L, %L, ''pre'', 0, %L, %L, true)', :B, :'vana', :'deta', :'coa' || '/checks/x.jpg')));
select log_export(:'lmon'::date, :'lmon'::date + 6, 0);
select pg_temp.ok('C last_export is about C only', (last_export()->'recent'->0->>'server_rows')::int = 0);
select pg_temp.ok('C rating_stats ignores A', (rating_stats(current_date - 30, current_date + 1)->>'n')::int = 0);
select pg_temp.ok('C import into own company only', (select count(*) from vehicles where company_id = :'coa' and name = '9号車') = 0);
reset role;
-- RLS write: C cannot update A rows
select pg_temp.as_user(:C); set role authenticated;
update vehicles set name = 'hacked' where id = :'vana';
reset role;
select pg_temp.ok('C cannot rename A vehicle', (select name from vehicles where id = :'vana') <> 'hacked');

-- ================= 2. grant sweep =================
select pg_temp.ok('anon can execute only job_eta and rate_by_token',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.prokind = 'f' and has_function_privilege('anon', p.oid, 'execute')
                and p.proname not in ('job_eta', 'rate_by_token')
                and p.prorettype <> 'trigger'::regtype
                and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')),
  (select string_agg(p.proname, ', ') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f' and has_function_privilege('anon', p.oid, 'execute')
      and p.proname not in ('job_eta', 'rate_by_token') and p.prorettype <> 'trigger'::regtype
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')));
select pg_temp.ok('anon has no table privileges',
  not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relkind in ('r', 'v', 'm')
                and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
                and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('anon', c.oid, 'insert')
                  or has_table_privilege('anon', c.oid, 'update') or has_table_privilege('anon', c.oid, 'delete'))),
  (select string_agg(c.relname, ', ') from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r', 'v', 'm') and has_table_privilege('anon', c.oid, 'select')
      and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')));
select pg_temp.ok('internal helpers not callable by authenticated',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname in ('pin_check', 'lineworks_send', 'lineworks_flush', 'company_is_empty')
                and has_function_privilege('authenticated', p.oid, 'execute')),
  (select string_agg(p.proname, ', ') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in ('pin_check', 'lineworks_send', 'lineworks_flush', 'company_is_empty')
      and has_function_privilege('authenticated', p.oid, 'execute')));
select pg_temp.ok('security definer functions pin search_path',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.prosecdef and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')),
  (select string_agg(p.proname, ', ') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prosecdef and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')));

-- ================= 4. driver refused manager-only work =================
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('driver: confirm_checks refused', pg_temp.fails(format('select confirm_checks(array[%L]::uuid[], ''in_person'')', :'chka'))
                                                     or (select confirmed_at from checks where id = :'chka') is null);
select pg_temp.ok('driver: set_lineworks_hook refused', pg_temp.fails('select set_lineworks_hook(''https://webhook.worksmobile.com/message/abcdefgh12'')'));
select pg_temp.ok('driver: import_vehicles refused', pg_temp.fails('select import_vehicles(''[{"name":"x"}]'')'));
select pg_temp.ok('driver: import_sites refused', pg_temp.fails('select import_sites(''[{"name":"x","lat":35,"lng":139}]'')'));
select pg_temp.ok('driver: correct_rating refused', pg_temp.fails(format('select correct_rating(%L, 1, ''x'')', :'joba')));
select pg_temp.ok('driver: create_invite refused', pg_temp.fails('select create_invite(''誰か'')'));
select pg_temp.ok('driver: office_check refused', pg_temp.fails(format(
  'select office_check(%L, %L, ''pre'', 0, %L, %L, true)', :B, :'vana', :'deta', :'coa' || '/checks/y.jpg')));
select pg_temp.ok('driver: share_job on a job that is not theirs refused', (select driver_id from jobs where id = :'joba2') is distinct from :B
                                                 and pg_temp.fails(format('select share_job(%L)', :'joba2')));
select pg_temp.ok('driver: log_export refused', pg_temp.fails(format('select log_export(%L, %L, 1)', :'lmon', :'lmon')));
select pg_temp.ok('driver: last_export is null', last_export() is null);
select pg_temp.ok('driver: lineworks_hook is null', lineworks_hook() is null);
select pg_temp.ok('driver: no direct manager_pins', pg_temp.fails('select count(*) from manager_pins'));
select pg_temp.ok('driver: no direct company_hooks', pg_temp.fails('select count(*) from company_hooks'));
select pg_temp.ok('driver: no direct record_exports', pg_temp.fails('select count(*) from record_exports'));
select pg_temp.ok('driver: rating_changes hidden', pg_temp.fails('select count(*) from rating_changes')
                                                  or pg_temp.val('select count(*) from rating_changes') = '0');
reset role;
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('manager: no direct manager_pins either', pg_temp.fails('select count(*) from manager_pins'));
select pg_temp.ok('manager: no direct company_hooks either', pg_temp.fails('select count(*) from company_hooks'));
reset role;

-- ================= 5. job_eta privacy and expiry =================
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon;
select pg_temp.ok('eta: ok for a live job', (job_eta(:'toka')->>'ok')::boolean);
select pg_temp.ok('eta: no title key', not (job_eta(:'toka') ? 'title'));
select pg_temp.ok('eta: no coordinates', job_eta(:'toka')::text !~ '(lat|lng|position|phone)');
select pg_temp.ok('eta: short token refused', not (job_eta('abc')->>'ok')::boolean);
select pg_temp.ok('eta: token of job 2 returns job 2', job_eta(:'toka2')->>'kind' is distinct from job_eta(:'toka')->>'kind');
reset role;
update jobs set driver_id = :A, vehicle_id = :'vana', status = 'assigned' where id = :'joba';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon;
select pg_temp.ok('eta: no tech name when the name has no space (佐藤一郎)', job_eta(:'toka')->>'tech' is null);
reset role;
update jobs set driver_id = :B where id = :'joba';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon;
select pg_temp.ok('eta: family name only (鈴木)', job_eta(:'toka')->>'tech' = '鈴木');
reset role;
update jobs set status = 'cancelled' where id = :'joba2';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon; select pg_temp.ok('eta: cancelled -> ok false', not (job_eta(:'toka2')->>'ok')::boolean); reset role;
update jobs set status = 'assigned', shared_at = now() - interval '8 days' where id = :'joba2';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon; select pg_temp.ok('eta: shared over 7 days ago -> ok false', not (job_eta(:'toka2')->>'ok')::boolean); reset role;
update jobs set shared_at = now(), status = 'done', finished_at = now() - interval '47 hours' where id = :'joba2';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon;
select pg_temp.ok('eta: done 47 h ago -> still ok', (job_eta(:'toka2')->>'ok')::boolean);
select pg_temp.ok('rating: works within 48 h', (rate_by_token(:'toka2', 3)->>'ok')::boolean);
reset role;
update jobs set finished_at = now() - interval '49 hours' where id = :'joba2';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false); set role anon;
select pg_temp.ok('eta: done 49 h ago -> ok false', not (job_eta(:'toka2')->>'ok')::boolean);
select pg_temp.ok('rating: refused after 48 h', not coalesce((rate_by_token(:'toka2', 1)->>'ok')::boolean, false));
select pg_temp.ok('rating: not before done', not coalesce((rate_by_token(:'toka', 3)->>'ok')::boolean, false));
reset role;
update jobs set finished_at = now() - interval '1 hour' where id = :'joba2';
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('rating: refused while signed in', (rate_by_token(:'toka2', 1)->>'staff')::boolean);
reset role;

-- ================= 6. storage and office photos =================
grant insert, select on storage.objects to authenticated;
select pg_temp.as_user(:D); set role authenticated;
select pg_temp.ok('storage: C driver cannot upload into A folder', pg_temp.fails(format(
  'insert into storage.objects (bucket_id, name) values (''fleet-photos'', %L)', :'coa' || '/checks/evil.jpg')));
select pg_temp.ok('storage: C driver can upload into C folder', not pg_temp.fails(format(
  'insert into storage.objects (bucket_id, name) values (''fleet-photos'', %L)', :'coc' || '/checks/own.jpg')));
reset role;
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('storage: A cannot read C photos', (select count(*) from storage.objects where name like :'coc' || '/%') = 0);
select set_my_pin('4821') = 'ok' as pinset \gset
reset role;
insert into storage.objects (bucket_id, name, created_at) values
  ('fleet-photos', :'coa' || '/checks/old.jpg', now() - interval '20 minutes'),
  ('fleet-photos', :'coa' || '/checks/new.jpg', now()),
  ('fleet-photos', :'coc' || '/checks/other.jpg', now());
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('office_check: photo older than 15 min refused', pg_temp.fails(format(
  'select office_check(%L, %L, ''pre'', 0, %L, %L, true)', :B, :'vana', :'deta', :'coa' || '/checks/old.jpg')));
select pg_temp.ok('office_check: other company folder refused', pg_temp.fails(format(
  'select office_check(%L, %L, ''pre'', 0, %L, %L, true)', :B, :'vana', :'deta', :'coc' || '/checks/other.jpg')));
select pg_temp.ok('office_check: fresh own photo saved', (pg_temp.val(format(
  'select office_check(%L, %L, ''pre'', 0, %L, %L, true, ''{}'', %L, ''4821'')->>''confirmed''', :B, :'vana', :'deta', :'coa' || '/checks/new.jpg', :A))) = 'true');
select pg_temp.ok('office_check: same photo twice refused', pg_temp.fails(format(
  'select office_check(%L, %L, ''post'', 0, %L, %L, true)', :B, :'vana', :'deta', :'coa' || '/checks/new.jpg')));
reset role;

-- ================= 7. PIN lock, invites, leaving a company =================
select pg_temp.as_user(:A, false); set role authenticated;
select pg_temp.ok('pin: right pin ok', office_unlock(:A, '4821') = 'ok');
select office_unlock(:A, '0001') from generate_series(1, 4);
select pg_temp.ok('pin: right pin resets the count', office_unlock(:A, '4821') = 'ok');
reset role;
select pg_temp.ok('pin: failed and total_failed reset to 0', (select failed = 0 and total_failed = 0 from manager_pins where user_id = :A));
update manager_pins set total_failed = 19, failed = 0 where user_id = :A;
select pg_temp.as_user(:A, false); set role authenticated;
select pg_temp.ok('pin: 20th miss locks', office_unlock(:A, '0001') = 'locked');
reset role;
select pg_temp.ok('pin: 20 misses = locked until a new PIN', (select locked_until = 'infinity' from manager_pins where user_id = :A));
update manager_pins set locked_until = now() - interval '1 minute' where user_id = :A and false;  -- (no time travel needed)
select pg_temp.as_user(:A, false); set role authenticated;
select pg_temp.ok('pin: stale sign-in cannot reset a locked PIN', set_my_pin('5930', '4821') <> 'ok');
select pg_temp.as_user(:A, true);
select pg_temp.ok('pin: fresh password sign-in sets a new PIN', set_my_pin('5930') = 'ok');
select pg_temp.ok('pin: new PIN works', office_unlock(:A, '5930') = 'ok');
reset role;
select pg_temp.ok('pin: alerts raised for the locks', (select count(*) from alerts where kind = 'pin_lock' and company_id = :'coa') >= 1);
-- single-use invite
select pg_temp.as_user(:E); set role authenticated;
select pg_temp.ok('invite: used code refused for a second person', pg_temp.fails(format('select join_company(%L, ''二人目'')', :'inv_b')));
-- E makes an empty company, then can join A with a fresh invite
select create_company('Eの空会社', '伊藤 五郎') is not null;
reset role;
select pg_temp.as_user(:A); set role authenticated;
select create_invite('伊藤 五郎') as inv_e \gset
reset role;
select pg_temp.as_user(:E); set role authenticated;
select pg_temp.ok('join: leaving an empty own company works', pg_temp.val(format('select join_company(%L, ''伊藤 五郎'')', :'inv_e')) = :'coa');
reset role;
select pg_temp.ok('join: empty company deleted with audit row', (select count(*) from company_deletions where user_id = :E) = 1);
-- C's company is not empty: C cannot leave it with A's company code
select invite_code as codea from companies where id = :'coa' \gset
select pg_temp.as_user(:C); set role authenticated;
select pg_temp.ok('join: non-empty company cannot be left', pg_temp.fails(format('select join_company(%L, ''高橋 三郎'')', :'codea')));
reset role;
select pg_temp.ok('join: C still in C', (select company_id from members where user_id = :C) = :'coc');

-- ================= 3. weekly copy logic (assertions) =================
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('export: last week not done at start', not (last_export()->>'last_week_done')::boolean);
select log_export(:'lmon'::date, :'lmon'::date + 6, 2);
select pg_temp.ok('export: short file does not count', not (last_export()->>'last_week_done')::boolean and (last_export()->>'last_week_saved')::boolean);
select log_export(:'lmon'::date, :'lmon'::date + 6, 3);
select pg_temp.ok('export: full file counts', (last_export()->>'last_week_done')::boolean);
select pg_temp.ok('export: server counted 3', (last_export()->'recent'->0->>'server_rows')::int = 3);
select pg_temp.ok('export: reversed period refused', pg_temp.fails(format('select log_export(%L, %L, 1)', :'lmon'::date + 3, :'lmon')));
reset role;
set fleet.seeding = 'on';
insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, detector_id)
values (:'coa', :'vana', :B, 'post', ((:'lmon'::date + 1)::timestamp at time zone 'Asia/Tokyo') + interval '18 hours', 0, :'deta');
set fleet.seeding = 'off';
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('export: late arrival reopens', not (last_export()->>'last_week_done')::boolean);
select log_export(:'lmon'::date, :'lmon'::date + 6, 4);
select pg_temp.ok('export: resave closes', (last_export()->>'last_week_done')::boolean);
reset role;
select pg_sleep(0.01);   -- the copy and the correction must not share a timestamp
insert into check_corrections (company_id, check_id, field, old_value, new_value, reason, corrected_by, corrected_name)
values (:'coa', :'chka', 'instruction', null, '注意', 'テスト', :A, '佐藤一郎');
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('export: later correction reopens', not (last_export()->>'last_week_done')::boolean);
reset role;

-- ================= LINE WORKS =================
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('lineworks: bad host refused', pg_temp.fails('select set_lineworks_hook(''https://evil.example.com/message/abcdefgh12'')'));
select set_lineworks_hook('https://webhook.worksmobile.com/message/abcDEF123_-xyz');
reset role;
delete from net.calls;
insert into alerts (company_id, kind, title, body) select :'coa', 'speeding', '速度', 'b' from generate_series(1, 14);
select pg_temp.ok('lineworks: 10 posts then hold', (select count(*) from net.calls) = 10);
insert into alerts (company_id, kind, title, body, driver_id) values (:'coa', 'alcohol', 'a', 'b', :B);
select pg_temp.ok('lineworks: alcohol never held', (select count(*) from net.calls) = 11);
select pg_temp.ok('lineworks: no names by default', (select body::text from net.calls order by id desc limit 1) !~ '鈴木');
update company_hooks set window_start = now() - interval '11 minutes' where company_id = :'coa';
select lineworks_flush();
select pg_temp.ok('lineworks: summary of held posts', (select count(*) from net.calls where body::text like '%ほか4件%') = 1);
insert into alerts (company_id, kind, title, body) select :'coc', 'speeding', 'C', 'b';
select pg_temp.ok('lineworks: company without a hook posts nothing', (select count(*) from net.calls where body::text like '%"C"%') = 0);


-- ================= 8. phone write path (driver B writes straight into tables through RLS) =================
select pg_temp.as_user(:A); set role authenticated;
select create_invite('木村 六郎') as inv_f \gset
reset role;
\set F '''aaaaaaaa-0000-0000-0000-00000000000f'''
select pg_temp.as_user(:F); set role authenticated;
select join_company(:'inv_f', '木村 六郎') is not null;
reset role;
set fleet.seeding = 'on';
insert into detectors (company_id, name, kind) values (:'coc', 'C事務所', 'office');
select id as detc from detectors where company_id = :'coc' \gset
select id as locc from locations where company_id = :'coc' limit 1 \gset
insert into drives (company_id, vehicle_id, driver_id, started_at) values (:'coa', :'vana', :F, now() - interval '1 hour');
select id as drivef from drives where driver_id = :F \gset
insert into drive_points (drive_id, t, position) values (:'drivef', now() - interval '50 minutes', 'SRID=4326;POINT(139.7 35.6)');
insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, detector_id)
values (:'coa', :'vana', :F, 'pre', now() - interval '2 hours', 0, :'deta');
set fleet.seeding = 'off';
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('phone: check for another driver refused', pg_temp.fails(format(
  'insert into checks (company_id, vehicle_id, driver_id, kind, alcohol_mg_per_l, detector_id) values (%L, %L, %L, ''pre'', 0, %L)', :'coa', :'vana', :F, :'deta')));
select pg_temp.ok('phone: check into company C refused', pg_temp.fails(format(
  'insert into checks (company_id, vehicle_id, driver_id, kind, alcohol_mg_per_l, detector_id) values (%L, %L, %L, ''pre'', 0, %L)', :'coc', :'vanc', :B, :'detc')));
select pg_temp.ok('phone: check on company C van refused', pg_temp.fails(format(
  'insert into checks (company_id, vehicle_id, driver_id, kind, alcohol_mg_per_l, detector_id) values (%L, %L, %L, ''pre'', 0, %L)', :'coa', :'vanc', :B, :'deta')));
select pg_temp.ok('phone: check with company C detector refused', pg_temp.fails(format(
  'insert into checks (company_id, vehicle_id, driver_id, kind, alcohol_mg_per_l, detector_id) values (%L, %L, %L, ''pre'', 0, %L)', :'coa', :'vana', :B, :'detc')));
select pg_temp.ok('phone: own check saves', not pg_temp.fails(format(
  'insert into checks (company_id, vehicle_id, driver_id, kind, alcohol_mg_per_l, detector_id, confirmed_by, confirmed_at, confirmed_name) values (%L, %L, %L, ''pre'', 0, %L, %L, now(), ''偽'')', :'coa', :'vana', :B, :'deta', :A)));
reset role;
select pg_temp.ok('phone: self-confirmation stripped', (select confirmed_by is null and confirmed_at is null from checks where driver_id = :B order by created_at desc limit 1));
select id as chkb from checks where driver_id = :B order by created_at desc limit 1 \gset
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.run(format('update checks set alcohol_mg_per_l = 0.5 where id = %L', :'chkb'));
select pg_temp.run(format('delete from checks where id = %L', :'chkb'));
reset role;
select pg_temp.ok('phone: own check cannot be changed or deleted', (select alcohol_mg_per_l = 0 from checks where id = :'chkb'));
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('phone: drive on company C van refused', pg_temp.fails(format(
  'insert into drives (company_id, vehicle_id, driver_id, started_at) values (%L, %L, %L, now())', :'coa', :'vanc', :B)));
select pg_temp.ok('phone: drive into company C refused', pg_temp.fails(format(
  'insert into drives (company_id, vehicle_id, driver_id, started_at) values (%L, %L, %L, now())', :'coc', :'vanc', :B)));
select pg_temp.ok('phone: points on another driver''s drive refused', pg_temp.fails(format(
  'insert into drive_points (drive_id, t, position) values (%L, now(), ''SRID=4326;POINT(139.7 35.6)'')', :'drivef')));
insert into drives (company_id, vehicle_id, driver_id, started_at) values (:'coa', :'vana', :B, now()) returning id as driveb \gset
select pg_temp.run(format('update drives set company_id = %L, vehicle_id = %L where id = %L', :'coc', :'vanc', :'driveb'));
select pg_temp.run(format('update drives set vehicle_id = %L where id = %L', :'vanc', :'driveb'));
select pg_temp.run(format('update drives set driver_id = %L where id = %L', :F, :'driveb'));
reset role;
select pg_temp.ok('phone: own drive cannot move to another company, van or driver', (select company_id = :'coa' and vehicle_id = :'vana' and driver_id = :B from drives where id = :'driveb'));
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('phone: stop on company C van refused', pg_temp.fails(format(
  'insert into stops (company_id, vehicle_id, driver_id, position, arrived_at) values (%L, %L, %L, ''SRID=4326;POINT(139.7 35.6)'', now())', :'coa', :'vanc', :B)));
select pg_temp.ok('phone: stop at company C site refused', pg_temp.fails(format(
  'insert into stops (company_id, vehicle_id, driver_id, location_id, position, arrived_at) values (%L, %L, %L, %L, ''SRID=4326;POINT(139.7 35.6)'', now())', :'coa', :'vana', :B, :'locc')));
select pg_temp.ok('phone: incident on company C van refused', pg_temp.fails(format(
  'insert into incidents (company_id, vehicle_id, driver_id, kind, occurred_at, description) values (%L, %L, %L, ''near_miss'', now(), ''x'')', :'coa', :'vanc', :B)));
select pg_temp.ok('phone: incident for another driver refused', pg_temp.fails(format(
  'insert into incidents (company_id, vehicle_id, driver_id, kind, occurred_at, description) values (%L, %L, %L, ''near_miss'', now(), ''x'')', :'coa', :'vana', :F)));
-- 2. same company, other driver
select pg_temp.ok('read: no other driver''s checks', (select count(*) from checks where driver_id = :F) = 0);
select pg_temp.ok('read: no other driver''s drives', (select count(*) from drives where driver_id = :F) = 0);
select pg_temp.ok('read: no other driver''s points', (select count(*) from drive_points where drive_id = :'drivef') = 0);
reset role;
-- 4. a manager cannot confirm their own check
set fleet.seeding = 'on';
insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, detector_id)
values (:'coa', :'vana', :A, 'pre', now() - interval '1 hour', 0, :'deta') returning id as chkown \gset
set fleet.seeding = 'off';
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.val(format('select confirm_checks(array[%L]::uuid[], ''in_person'')', :'chkown'));
reset role;
select pg_temp.ok('manager: own check stays unconfirmed', (select confirmed_at is null from checks where id = :'chkown'));


-- ================= 9. reports, fuel, speed events, drive limits =================
set fleet.seeding = 'on';
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at) values (:'coa', :'vana', :B, now() - interval '50 hours', now() - interval '48 hours') returning id as driveold \gset
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at) values (:'coa', :'vana', :B, now() - interval '100 hours', now() - interval '98 hours') returning id as driveold4 \gset
set fleet.seeding = 'off';
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('phone: fuel log on company C van refused', pg_temp.fails(format(
  'insert into fuel_logs (company_id, vehicle_id, driver_id, litres, yen) values (%L, %L, %L, 30, 5000)', :'coa', :'vanc', :B)));
select pg_temp.ok('phone: own fuel log saves', not pg_temp.fails(format(
  'insert into fuel_logs (company_id, vehicle_id, driver_id, litres, yen) values (%L, %L, %L, 30, 5000)', :'coa', :'vana', :B)));
select pg_temp.ok('phone: daily report on company C van refused', pg_temp.fails(format(
  'insert into daily_reports (company_id, vehicle_id, driver_id, day) values (%L, %L, %L, current_date)', :'coa', :'vanc', :B)));
select pg_temp.ok('phone: own daily report saves', not pg_temp.fails(format(
  'insert into daily_reports (company_id, vehicle_id, driver_id, day) values (%L, %L, %L, current_date)', :'coa', :'vana', :B)));
select pg_temp.run(format('update daily_reports set vehicle_id = %L where driver_id = %L', :'vanc', :B));
select pg_temp.ok('phone: speed event insert refused', pg_temp.fails(format(
  'insert into speed_events (company_id, vehicle_id, driver_id, started_at, ended_at, limit_kmh, max_speed_kmh) values (%L, %L, %L, now(), now(), 50, 40)', :'coa', :'vana', :B)));
select pg_temp.ok('phone: can end own open drive', pg_temp.run(format('update drives set ended_at = now() where id = %L', :'driveb')) = 'ok');
select pg_temp.ok('phone: the end time is saved', (select ended_at is not null from drives where id = :'driveb'));
select pg_temp.run(format('update drives set distance_m = 99999 where id = %L', :'driveb'));
select pg_temp.run(format('update drives set ended_at = now() where id = %L', :'driveold'));
select pg_temp.ok('phone: points inside the drive time save', not pg_temp.fails(format(
  'insert into drive_points (drive_id, t, position) values (%L, now() - interval ''1 minute'', ''SRID=4326;POINT(139.7 35.6)'')', :'driveb')));
select pg_temp.ok('phone: a stray point is dropped, not an error', not pg_temp.fails(format(
  'insert into drive_points (drive_id, t, position) values (%L, now() - interval ''30 days'', ''SRID=4326;POINT(139.7 35.6)'')', :'driveb')));
select pg_temp.ok('phone: a batch with one stale fix still saves the rest', pg_temp.run(format(
  'insert into drive_points (drive_id, t, position) values (%L, (select started_at from drives where id = %L) - interval ''10 minutes'', ''SRID=4326;POINT(139.7 35.6)''), (%L, now() - interval ''2 minutes'', ''SRID=4326;POINT(139.71 35.6)''), (%L, now() - interval ''3 minutes'', ''SRID=4326;POINT(139.72 35.6)'')',
  :'driveb', :'driveb', :'driveb', :'driveb')) = 'ok');
select pg_temp.ok('phone: late points within 3 days save', not pg_temp.fails(format(
  'insert into drive_points (drive_id, t, position) values (%L, now() - interval ''49 hours'', ''SRID=4326;POINT(139.7 35.6)'')', :'driveold')));
select pg_temp.ok('phone: points for a drive ended 4 days ago still save (7-day grace)', not pg_temp.fails(format(
  'insert into drive_points (drive_id, t, position) values (%L, now() - interval ''99 hours'', ''SRID=4326;POINT(139.7 35.6)'')', :'driveold4')));
select pg_temp.ok('phone: far-future end time refused', pg_temp.fails(format('update drives set ended_at = now() + interval ''1 year'' where id = %L', :'driveb')));
select pg_temp.ok('phone: end long before start refused', pg_temp.fails(format('update drives set ended_at = started_at - interval ''2 hours'' where id = %L', :'driveb')));
select pg_temp.ok('phone: end 20 min ahead (fast clock) is saved', pg_temp.run(format('update drives set ended_at = now() + interval ''20 minutes'' where id = %L', :'driveb')) = 'ok');
select pg_temp.ok('phone: ... and clamped to now', (select ended_at <= now() from drives where id = :'driveb'));
select pg_temp.ok('phone: ending someone else''s drive changes nothing', pg_temp.run(format('update drives set ended_at = now() where id = %L', :'drivef')) = 'ok');
reset role;
select pg_temp.ok('phone: daily report cannot move to company C van', (select count(*) from daily_reports where driver_id = :B and vehicle_id = :'vanc') = 0);
select pg_temp.ok('phone: distance cannot be rewritten', (select distance_m from drives where id = :'driveb') <> 99999);
select pg_temp.ok('phone: other driver''s drive still open', (select ended_at is null from drives where id = :'drivef'));
select pg_temp.ok('phone: stale fix and stray point dropped and counted', (select points_dropped from drives where id = :'driveb') = 2);
select pg_temp.ok('phone: the 2 good points of the batch saved', (select count(*) from drive_points where drive_id = :'driveb' and t > now() - interval '5 minutes') >= 2);
set fleet.seeding = 'on';
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at) values (:'coa', :'vana', :B, now() - interval '9 days', now() - interval '8 days') returning id as driveold8 \gset
set fleet.seeding = 'off';
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.run(format('insert into drive_points (drive_id, t, position) values (%L, now() - interval ''8 days 1 hour'', ''SRID=4326;POINT(139.7 35.6)'')', :'driveold8'));
reset role;
select pg_temp.ok('phone: points for a drive ended 8 days ago dropped', (select count(*) from drive_points where drive_id = :'driveold8') = 0
                                                                   and (select points_dropped from drives where id = :'driveold8') = 1);
select pg_temp.ok('phone: drive ended 2 days ago cannot be changed', (select ended_at < now() - interval '47 hours' from drives where id = :'driveold'));

select pg_temp.as_user(:B); set role authenticated;
insert into drives (company_id, vehicle_id, driver_id, started_at) values (:'coa', :'vana', :B, now() - interval '30 minutes') returning id as drivefast \gset
insert into drive_points (drive_id, t, position) values (:'drivefast', now() - interval '10 minutes', 'SRID=4326;POINT(139.70 35.60)'), (:'drivefast', now() + interval '20 minutes', 'SRID=4326;POINT(139.71 35.61)');
select pg_temp.ok('finish_drive with a fast-clock last point works', pg_temp.run(format('select finish_drive(%L)', :'drivefast')) = 'ok');
reset role;
select pg_temp.ok('finish_drive end clamped to now', (select ended_at is not null and ended_at <= now() from drives where id = :'drivefast'));

-- ================= 0030: hours and coaching =================
select pg_temp.ok('break: none up to 6 h, 45 min, 1 h over 8 h of work', legal_break_h(6) = 0 and legal_break_h(6.5) = 0.5 and legal_break_h(8) = 0.75 and legal_break_h(8.75) = 0.75 and legal_break_h(9) = 1 and legal_break_h(12) = 1);
select pg_temp.as_user(:C); set role authenticated;
select create_invite('勤務 太郎') as inv_h \gset
reset role;
\set H '''aaaaaaaa-0000-0000-0000-00000000001a'''
insert into auth.users (id) values (:H) on conflict do nothing;
select pg_temp.as_user(:H); set role authenticated;
select join_company(:'inv_h', '勤務 太郎') is not null;
reset role;
-- March 2025: a 9.5 h day (0.5 h over), a 12 h day (3 h over) and a 5 h day (no break). No other rows in that month.
set fleet.seeding = 'on';
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at)
select :'coc', (select id from vehicles where company_id = :'coc' limit 1), :H, d::timestamptz, d::timestamptz + make_interval(mins => m)
from (values ('2025-03-03 08:30+09', 570), ('2025-03-04 08:00+09', 720), ('2025-03-05 09:00+09', 300)) v(d, m);
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at)
select :'coc', (select id from vehicles where company_id = :'coc' limit 1), :H, '2025-03-10 09:00+09', '2025-03-12 09:00+09';
set fleet.seeding = 'off';
select pg_temp.as_user(:C); set role authenticated;
select pg_temp.ok('hours: a day closed two days late is left out and counted', (select days_left_out = 1 and drive_h = 26.5 from hours_month('2025-03-15') where user_id = :H), (select h::text from hours_month('2025-03-15') h where user_id = :H));
select pg_temp.ok('hours: breaks come off work and overtime', (select days = 3 and span_h = 26.5 and break_h = 2.0 and work_h = 24.5 and over_h = 3.5 and over_year_h = 3.5 and warn is null from hours_month('2025-03-15') where user_id = :H),
  (select h::text from hours_month('2025-03-15') h where user_id = :H));
reset role;
update members set active = false where user_id = :H;
select pg_temp.as_user(:C); set role authenticated;
select pg_temp.ok('hours: a person who left stays on the month they worked', exists (select 1 from hours_month('2025-03-15') where user_id = :H));
select pg_temp.ok('hours: ... and not on later months', not exists (select 1 from hours_month('2025-04-15') where user_id = :H));
reset role;
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('hours: company A does not see company C people', not exists (select 1 from hours_month('2025-03-15') where user_id = :H));
reset role;
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('hours: a driver sees only their own row', (select count(*) = 1 and bool_and(user_id = :B) from hours_month()));
select pg_temp.ok('training: driver cannot write or read the log', pg_temp.fails('select add_training(null, ''x'', null, null)') and (select count(*) from training_list()) = 0);
reset role;
insert into drives (company_id, vehicle_id, driver_id, started_at, ended_at) values (:'coa', :'vana', :B, now() - interval '20 days 1 hour', now() - interval '20 days') returning id as drsp \gset
insert into speed_events (company_id, drive_id, vehicle_id, driver_id, started_at, ended_at, max_speed_kmh, limit_kmh) values (:'coa', :'drsp', :'vana', :B, now() - interval '20 days', now() - interval '20 days' + interval '20 seconds', 58, 50) returning id as spev \gset
insert into alerts (company_id, kind, title, body, driver_id, ref_id) values (:'coa', 'speeding', '速度超過', 'y', :B, :'spev') returning id as spd \gset
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('training: attendees of another company are dropped', pg_temp.run(format('select add_training(null, ''冬道の講習'', null, array[%L, %L]::uuid[])', :B, :D)) = 'ok');
select pg_temp.ok('training: ... and the driver of this company is kept', (select jsonb_array_length(attendees) = 1 from training_list() where topic = '冬道の講習'));
select coach_alert(:'spd', '速度を守る') as tr1 \gset
select pg_temp.ok('coach_alert twice gives the same record', coach_alert(:'spd', '二回目') = :'tr1');
select pg_temp.ok('coach_alert left one record tied to the alert', (select count(*) = 1 and max(alerts) = 1 and max(note) = '速度を守る' from training_list() where topic like '個別指導：%'));
reset role;
select pg_temp.ok('coached alert is resolved', (select resolved_at is not null and training_id is not null from alerts where id = :'spd'));
select pg_temp.ok('coach_alert wrote the first note on the speeding event', (select coaching_note = '速度を守る' from speed_events where id = :'spev'));
select pg_temp.as_user(:C); set role authenticated;
select pg_temp.ok('company C cannot coach on company A alert', pg_temp.fails(format('select coach_alert(%L, ''x'')', :'spd')) and not exists (select 1 from training_list()));
reset role;

-- ================= 0031: how long the 到着予定 link lives =================
insert into jobs (company_id, location_id, vehicle_id, driver_id, kind, title, window_start, window_end, status)
values (:'coa', :'loca', :'vana', :B, 'repair', '先の予定', now() + interval '1 day', now() + interval '1 day 2 hours', 'assigned') returning id as jobl \gset
select pg_temp.as_user(:A); set role authenticated;
select share_job(:'jobl') as tokl \gset
reset role;
update jobs set shared_at = now() - interval '14 days' where id = :'jobl';
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false);
set role anon;
select pg_temp.ok('eta: shared 14 days ago for a visit tomorrow -> works', (job_eta(:'tokl')->>'ok')::boolean);
reset role;
update jobs set status = 'done', finished_at = now() - interval '1 hour', window_end = now() - interval '2 hours' where id = :'jobl';
set role anon;
select pg_temp.ok('rating: link shared 14 days ago, visit done today -> accepted', (rate_by_token(:'tokl', 3)->>'ok')::boolean);
reset role;
update jobs set status = 'assigned', finished_at = null, window_start = now() - interval '9 days', window_end = now() - interval '8 days' where id = :'jobl';
set role anon;
select pg_temp.ok('eta: share and window both over 7 days ago -> dead', not (job_eta(:'tokl')->>'ok')::boolean);
reset role;
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('eta: sharing again keeps the same link', share_job(:'jobl') = :'tokl');
reset role;
select set_config('request.jwt.claim.sub', '', false), set_config('request.jwt.claims', '', false);
set role anon;
select pg_temp.ok('eta: ... and brings it back to life', (job_eta(:'tokl')->>'ok')::boolean);
reset role;

-- ================= 0033 =================
select pg_temp.as_user(:B); set role authenticated;
select (build_daily_report(:'vana', '2026-11-02')).id as rep33 \gset
select pg_temp.ok('report: driver cannot approve their own', pg_temp.fails(format('update daily_reports set approved_at = now() where id = %L', :'rep33')));
select pg_temp.ok('report: driver cannot change the distance', pg_temp.fails(format('update daily_reports set distance_m = 1 where id = %L', :'rep33')));
select pg_temp.ok('report: driver cannot insert an approved one', pg_temp.fails(format('insert into daily_reports (company_id, vehicle_id, driver_id, day, approved_at) values (%L, %L, %L, ''2026-11-03'', now())', :'coa', :'vana', :B)));
select pg_temp.ok('report: driver submits', pg_temp.run(format('update daily_reports set submitted_at = now(), odometer_end_km = 5, note = ''n'' where id = %L', :'rep33')) = 'ok');
select pg_temp.ok('report: it is submitted', (select submitted_at is not null and note = 'n' from daily_reports where id = :'rep33'));
select pg_temp.run(format('update daily_reports set note = ''changed'' where id = %L', :'rep33'));
select pg_temp.ok('report: no change after submitting', (select note = 'n' from daily_reports where id = :'rep33'));
select pg_temp.as_user(:A);
select approve_report(:'rep33');
select pg_temp.ok('report: manager approves', (select approved_at is not null from daily_reports where id = :'rep33'));
select import_sites('[{"row":2,"name":"業種なし店","lat":35.61,"lng":139.71}]') is not null;
select pg_temp.ok('import: a site without 業種 is listed', site_list()::text like '%業種なし店%');
select pg_temp.ok('demo tools: not callable by a manager', not exists (select 1 from pg_proc where proname like 'fleet_demo_\_%' and has_function_privilege('authenticated', oid, 'execute')));
insert into vehicles (company_id, name, shaken_due) values (:'coa', '99号車', current_date + 7) returning id as van33 \gset
select pg_temp.ok('van: on the board', exists (select 1 from day_board(current_date) where vehicle_id = :'van33'));
update vehicles set retired_on = current_date where id = :'van33';
select pg_temp.ok('van retired: off the board', not exists (select 1 from day_board(current_date) where vehicle_id = :'van33'));
select pg_temp.ok('van retired: still there for past days', exists (select 1 from day_board(current_date - 1) where vehicle_id = :'van33'));
select pg_temp.ok('van retired: manager still sees it', exists (select 1 from vehicles where id = :'van33'));
select pg_temp.as_user(:B);
select pg_temp.ok('van retired: driver does not', not exists (select 1 from vehicles where id = :'van33'));
reset role;
select raise_due_date_alerts() is not null;
select pg_temp.ok('van retired: no due alert', not exists (select 1 from alerts where vehicle_id = :'van33'));

-- ================= 0034: 日報 inbox =================
select (now() at time zone 'Asia/Tokyo')::date as today \gset
set fleet.seeding = 'on';
insert into drives (company_id, vehicle_id, driver_id, client_id, started_at, ended_at, distance_m)
select :'coa', :'vana', :B, gen_random_uuid(), ((:'today'::date - i)::timestamp + interval '9 hours') at time zone 'Asia/Tokyo', ((:'today'::date - i)::timestamp + interval '10 hours') at time zone 'Asia/Tokyo', case when i = 5 then 100 else 12000 end
from unnest(array[0, 2, 3, 5, 40]) i;
insert into daily_reports (company_id, vehicle_id, driver_id, day, submitted_at, odometer_end_km, distance_m) values
  (:'coa', :'vana', :B, :'today'::date - 2, now(), 900, 12000), (:'coa', :'vana', :B, :'today'::date - 6, now(), 1000, 5000), (:'coa', :'vana', :B, :'today'::date - 30, now(), 800, 5000);
set fleet.seeding = 'off';
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('inbox: a sent report is waiting, even a month old', (select count(*) from report_inbox(14) where status = 'waiting' and day in (:'today'::date - 2, :'today'::date - 6, :'today'::date - 30)) = 3);
select pg_temp.ok('inbox: a driven day without a report is missing', exists (select 1 from report_inbox(14) where status = 'missing' and day = :'today'::date - 3 and driver_id = :B and distance_m >= 12000));
select pg_temp.ok('inbox: today, 100 m and 40 days ago are not chased', not exists (select 1 from report_inbox(14) where status = 'missing' and day in (:'today'::date, :'today'::date - 5, :'today'::date - 40)));
select pg_temp.ok('inbox: the odometer before is the last one sent', (select prev_odometer_km from report_inbox(14) where status = 'waiting' and day = :'today'::date - 2) = 1000);
select array_agg(report_id) as wait34 from report_inbox(14) where status = 'waiting' \gset
select pg_temp.as_user(:B);
select pg_temp.ok('open reports: earlier driven days only', (select bool_and(day < :'today'::date and distance_m >= 500) and bool_or(day = :'today'::date - 3) from my_open_reports()));
select (build_daily_report(:'vana', :'today'::date - 3)).id as late35 \gset
select pg_temp.ok('open reports: building it does not count as sent', exists (select 1 from my_open_reports() where day = :'today'::date - 3));
select pg_temp.ok('open reports: a past day can be sent', pg_temp.run(format('update daily_reports set submitted_at = now(), note = ''遅れ'' where id = %L', :'late35')) = 'ok');
select pg_temp.ok('open reports: then it is gone from the list', not exists (select 1 from my_open_reports() where day = :'today'::date - 3));
select pg_temp.as_user(:D);
select pg_temp.ok('open reports: another driver sees none of them', not exists (select 1 from my_open_reports() where vehicle_id = :'vana'));
select pg_temp.as_user(:C);
select pg_temp.ok('inbox: company C sees none of A', not exists (select 1 from report_inbox(62) where driver_id = :B));
select pg_temp.ok('inbox: company C confirms none of A', approve_reports(:'wait34') = 0);
select pg_temp.as_user(:B);
select pg_temp.ok('inbox: a driver cannot read or confirm', pg_temp.fails('select report_inbox(14)') and pg_temp.fails(format('select approve_reports(%L)', :'wait34')));
select pg_temp.as_user(:A);
select pg_temp.ok('inbox: the true number comes with the rows', (select bool_and(waiting_total = (select count(*) from daily_reports where company_id = my_company() and submitted_at is not null and approved_at is null)) from report_inbox(14) where status = 'waiting'));
select pg_temp.ok('inbox: a working driver can be asked', (select bool_and(active) from report_inbox(14) where driver_id = :B));
reset role; update members set active = false where user_id = :B; set role authenticated;
select pg_temp.ok('inbox: a stopped driver is marked', (select bool_and(not active) from report_inbox(14) where driver_id = :B));
reset role; update members set active = true where user_id = :B; set role authenticated;
select pg_temp.ok('site code: a second site cannot take it', pg_temp.fails('update locations set external_id = ''S1'' where external_id is distinct from ''S1'' and kind is not null'));
select id as loca34 from locations where company_id = my_company() and kind is not null order by name limit 1 \gset
select pg_temp.as_user(:C);
select pg_temp.ok('machine: not at another company''s site', pg_temp.run(format('insert into equipment (company_id, location_id, kind) values (%L, %L, ''製氷機'')', :'coc', :'loca34')) = 'ERROR: 現場が見つかりません');
select pg_temp.ok('machine: at its own site it can', pg_temp.run(format('insert into equipment (company_id, location_id, kind) values (%L, %L, ''製氷機'')', :'coc', :'locc')) = 'ok');
select pg_temp.as_user(:A);
select pg_temp.ok('site list carries the customer code', site_list()::text like '%"code": "S1"%');
select pg_temp.ok('inbox: a report sent late reaches the office', exists (select 1 from report_inbox(14) where status = 'waiting' and report_id = :'late35'));
select approve_report(:'late35');
select pg_temp.ok('inbox: confirms them all once', approve_reports(:'wait34') = array_length(:'wait34'::uuid[], 1) and approve_reports(:'wait34') = 0);
select pg_temp.ok('inbox: nothing left waiting', not exists (select 1 from report_inbox(14) where status = 'waiting'));
reset role;
select pg_temp.ok('inbox: who confirmed is kept', (select bool_and(approved_by = :A) from daily_reports where id = any(:'wait34'::uuid[])));

-- 0036: change a visit, tell the driver, invite several people
select pg_temp.as_user(:A); set role authenticated;
select create_job((select id from locations where kind is not null order by name limit 1), 'repair', '水漏れ', 'scheduled',
  (:'today'::timestamp + interval '10 hours') at time zone 'Asia/Tokyo', (:'today'::timestamp + interval '12 hours') at time zone 'Asia/Tokyo') as j36 \gset
reset role;
update vehicles set locked_reason = null where id = :'vana';
update jobs set vehicle_id = :'vana', driver_id = :B, status = 'assigned' where id = :'j36' ;
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('notice: a visit put on today reaches the driver', (select count(*) = 1 and bool_and(body like '作業が入りました：10:00〜12:00 %（水漏れ）') from my_instructions() where body like '%水漏れ%'), (select string_agg(body, '|') from my_instructions()));
select pg_temp.as_user(:A);
select pg_temp.ok('notice: not mixed into 一斉指示', not exists (select 1 from instruction_list(30) where body like '%水漏れ%'));
select pg_temp.ok('notice: the office sees it is unread', (job_seen(:'j36')->>'sent_at') is not null and job_seen(:'j36')->>'seen_at' is null);
select pg_temp.ok('change: a new time is saved', (update_job(:'j36', '水漏れ', (:'today'::timestamp + interval '14 hours') at time zone 'Asia/Tokyo', (:'today'::timestamp + interval '16 hours') at time zone 'Asia/Tokyo')->>'day')::date = :'today'::date
  and (select due_at = window_end from jobs where id = :'j36'));
select pg_temp.as_user(:B);
select pg_temp.ok('notice: the unread one is replaced, not stacked', (select count(*) = 1 and bool_and(body like '作業の時間が変わりました：14:00〜16:00 %') from my_instructions() where body like '%水漏れ%'));
select ack_instruction((select id from my_instructions() where body like '%水漏れ%'));
select pg_temp.ok('change: a driver cannot', pg_temp.fails(format('select update_job(%L, ''x'')', :'j36')));
select pg_temp.ok('notice: a driver cannot read the read state', job_seen(:'j36') is null);
select pg_temp.as_user(:A);
select pg_temp.ok('notice: the office sees it was read', job_seen(:'j36')->>'seen_at' is not null);
select update_job(:'j36', '水漏れ');
select pg_temp.ok('notice: saving with nothing changed sends nothing', job_seen(:'j36')->>'seen_at' is not null);
select create_job((select id from locations where kind is not null order by name limit 1), 'cleaning', '重なり', 'scheduled',
  ((:'today'::date + 1)::timestamp + interval '9 hours') at time zone 'Asia/Tokyo', ((:'today'::date + 1)::timestamp + interval '11 hours') at time zone 'Asia/Tokyo') as k36 \gset
reset role; update jobs set vehicle_id = :'vana', driver_id = :B, status = 'assigned' where id = :'k36'; set role authenticated;
select pg_temp.ok('notice: tomorrow''s work is not announced today', job_seen(:'k36') is null);
select pg_temp.ok('change: a clash is reported', jsonb_array_length(update_job(:'j36', '水漏れ', ((:'today'::date + 1)::timestamp + interval '10 hours') at time zone 'Asia/Tokyo', ((:'today'::date + 1)::timestamp + interval '12 hours') at time zone 'Asia/Tokyo')->'clash') = 1);
select pg_temp.ok('change: the end must follow the start', pg_temp.fails(format('select update_job(%L, ''x'', now() + interval ''2 days'', now() + interval ''1 day'')', :'j36')));
select pg_temp.ok('change: not into the past', pg_temp.fails(format('select update_job(%L, ''x'', now() - interval ''3 days'', now() - interval ''2 days'')', :'j36')));
select pg_temp.as_user(:B);
select pg_temp.ok('notice: moved to another day says so', exists (select 1 from my_instructions() where body like '作業が%月%日に変わりました：14:00〜16:00 %'));
select pg_temp.as_user(:C);
select pg_temp.ok('change: another company cannot', pg_temp.fails(format('select update_job(%L, ''x'')', :'j36')) and job_seen(:'j36') is null);
select pg_temp.as_user(:A);
select pg_temp.ok('invites: one code each', (select count(*) = 3 and count(distinct code) = 3 from create_invites(array['山田 太郎', ' 佐藤 花子 ', '高橋 一'])));
select pg_temp.ok('invites: one bad name stops them all', pg_temp.fails('select create_invites(array[''渡辺 三郎'', ''x''])') and not exists (select 1 from invites where name = '渡辺 三郎'));
select pg_temp.as_user(:B);
select pg_temp.ok('invites: a driver cannot', pg_temp.fails('select create_invites(array[''山田 太郎''])'));
reset role;
select pg_temp.as_user(:A); update jobs set driver_id = :D where id = :'k36'; update jobs set window_start = now(), window_end = now() + interval '1 hour' where id = :'k36'; update jobs set status = 'cancelled' where id = :'k36';
select pg_temp.ok('notice: a cancelled visit tells its driver', exists (select 1 from instructions where job_id = :'k36' and targets = array[:D::uuid] and body like '作業が取り消されました%'));

-- 0037: plan a day of inspections
reset role;
select pg_temp.as_user(:A); set role authenticated;
select import_sites('[{"row":2,"name":"近い店","code":"P1","lat":35.6205,"lng":139.7305,"kind":"飲食店"},{"row":3,"name":"遠い店","code":"P3","lat":35.70,"lng":139.80,"kind":"飲食店"},{"row":4,"name":"中間の店","code":"P2","lat":35.65,"lng":139.75,"kind":"飲食店"}]');
reset role; update offices set depot = 'SRID=4326;POINT(139.73 35.62)' where company_id = (select company_id from members where user_id = :A); set role authenticated;
select array_agg(id order by external_id desc) as p37 from locations where external_id in ('P1', 'P2', 'P3') \gset
select plan_inspections(:'p37', :'today'::date + 3, '09:00') as r37 \gset
select pg_temp.ok('plan: nearest first, then the next nearest', (select string_agg(v->>'site', ',') from jsonb_array_elements(:'r37'::jsonb->'visits') v) = '近い店,中間の店,遠い店', :'r37');
select pg_temp.ok('plan: starts at the asked time and never overlaps', (select min((v->>'start')::timestamptz) = (:'today'::date + 3 + time '09:00') at time zone 'Asia/Tokyo' and count(distinct v->>'start') = 3 from jsonb_array_elements(:'r37'::jsonb->'visits') v));
select pg_temp.ok('plan: looking does not book anything', not exists (select 1 from jobs where location_id = any(:'p37'::uuid[])));
select pg_temp.ok('plan: not today or earlier', pg_temp.fails(format('select plan_inspections(%L, %L)', :'p37', :'today'::date)));
select pg_temp.ok('plan: a day that cannot fit is refused', pg_temp.fails(format('select plan_inspections(%L, %L, ''20:30'')', :'p37', :'today'::date + 3)));
select create_job((:'p37'::uuid[])[1], 'repair', '先約', 'scheduled', (:'today'::date + 3 + time '09:30') at time zone 'Asia/Tokyo', (:'today'::date + 3 + time '11:00') at time zone 'Asia/Tokyo') as b37 \gset
reset role; update jobs set vehicle_id = :'vana', driver_id = :B, status = 'assigned' where id = :'b37'; set role authenticated;
select pg_temp.ok('plan: goes round the van''s other visit', (select min((v->>'start')::timestamptz) >= (:'today'::date + 3 + time '11:00') at time zone 'Asia/Tokyo' from jsonb_array_elements(plan_inspections(:'p37', :'today'::date + 3, '09:00', :'vana')->'visits') v));
select plan_inspections(:'p37', :'today'::date + 3, '09:00', :'vana', true);
select pg_temp.ok('plan: books them on the van', (select count(*) = 3 and bool_and(status = 'assigned' and vehicle_id = :'vana' and kind = 'inspection') from jobs where location_id = any(:'p37'::uuid[]) and kind = 'inspection'));
select pg_temp.ok('plan: pressing twice does not book twice', pg_temp.fails(format('select plan_inspections(%L, %L, ''09:00'', null, true)', :'p37', :'today'::date + 4)));
select pg_temp.as_user(:B);
select pg_temp.ok('plan: a driver cannot', pg_temp.fails(format('select plan_inspections(%L, %L)', :'p37', :'today'::date + 5)));
select pg_temp.as_user(:C);
select pg_temp.ok('plan: another company cannot', pg_temp.fails(format('select plan_inspections(%L, %L)', :'p37', :'today'::date + 5)));
reset role;

-- 0037 again: lunch after a busy hour, a visit left over from long ago, one driver for two vans
select pg_temp.as_user(:A); set role authenticated;
select create_job((:'p37'::uuid[])[1], 'repair', '昼前', 'scheduled', (:'today'::date + 8 + time '09:30') at time zone 'Asia/Tokyo', (:'today'::date + 8 + time '11:30') at time zone 'Asia/Tokyo') as l37 \gset
reset role; update jobs set vehicle_id = :'vana', driver_id = :B, status = 'assigned' where id = :'l37';
update jobs set status = 'cancelled' where location_id = (:'p37'::uuid[])[1] and kind = 'inspection';
insert into jobs (company_id, location_id, kind, title, status, priority, window_start, window_end, due_at, created_at)
  select company_id, id, 'inspection', '古い点検', 'open', 'scheduled', now() - interval '20 days', now() - interval '20 days' + interval '1 hour', now() - interval '20 days', now() - interval '30 days' from locations where id = (:'p37'::uuid[])[1] returning id as o37 \gset
set role authenticated;
select plan_inspections((:'p37'::uuid[])[1:1], :'today'::date + 8, '09:00', :'vana') as q37 \gset
select pg_temp.ok('plan: lunch stays free after a busy morning', (:'q37'::jsonb->'visits'->0->>'start')::timestamptz = (:'today'::date + 8 + time '13:00') at time zone 'Asia/Tokyo', :'q37');
select pg_temp.ok('plan: says which old visit it moves', (:'q37'::jsonb->'visits'->0->>'was')::date = (now() at time zone 'Asia/Tokyo')::date - 20);
select plan_inspections((:'p37'::uuid[])[1:1], :'today'::date + 8, '09:00', :'vana', true);
select pg_temp.ok('plan: the old visit moves, no second one appears', (select count(*) = 1 and bool_and(id = :'o37' and status = 'assigned' and job_day(j) = :'today'::date + 8) from jobs j where location_id = (:'p37'::uuid[])[1] and kind = 'inspection' and status <> 'cancelled'));
do $$ begin perform plan_inspections((select array_agg(location_id) from jobs where title = '古い点検'), (now() at time zone 'Asia/Tokyo')::date + 9); perform pg_temp.ok('plan: refusal names the date', false);
exception when others then perform pg_temp.ok('plan: refusal names the date', sqlerrm like '%月%日に点検の予定があります', sqlerrm); end $$;
reset role;
begin;
insert into vehicles (company_id, name) select company_id, '二台目' from members where user_id = :A returning id as v2 \gset
insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, detector_id, created_at)
  select company_id, :'v2', driver_id, 'pre', checked_at, 0, detector_id, created_at from checks where vehicle_id = :'vana' and driver_id = :B and kind = 'pre' order by checked_at desc limit 1;
set role authenticated;
select create_job((:'p37'::uuid[])[2], 'repair', '同じ時間', 'scheduled', (:'today'::date + 8 + time '10:00') at time zone 'Asia/Tokyo', (:'today'::date + 8 + time '11:00') at time zone 'Asia/Tokyo') as c38 \gset
select coalesce((select v->>'clash' from jsonb_array_elements(vans_for_job(:'c38')) v where v->>'vehicle' = '二台目'), 'none') as d38 \gset
rollback; reset role;
select pg_temp.ok('coming days: the same driver on another van clashes too', :'d38' <> 'none', :'d38');

-- left over from an earlier day (reviewer, cycle 4), and coming days (0038)
select pg_temp.as_user(:A); set role authenticated;
select create_job((select id from locations where kind is not null order by name limit 1), 'emergency', '夜の緊急', 'emergency') as n36 \gset
select create_job((select id from locations where kind is not null order by name limit 1), 'repair', '翌日まで', 'next_day') as d36 \gset
reset role;
update jobs set created_at = (:'today'::date - 1 + time '23:40') at time zone 'Asia/Tokyo', window_start = (:'today'::date - 1 + time '23:40') at time zone 'Asia/Tokyo' where id = :'n36';
update jobs set vehicle_id = :'vana', driver_id = :B, status = 'assigned' where id in (:'n36', :'d36');
select pg_temp.as_user(:B); set role authenticated;
select pg_temp.ok('left over: last night''s emergency is in the driver''s app today', my_jobs(:'today')::text like '%夜の緊急%' and my_jobs(:'today'::date - 1)::text like '%夜の緊急%' and my_jobs(:'today'::date + 1)::text not like '%夜の緊急%');
-- Every field the iPhone app reads: a later file once nearly replaced 0020's my_jobs with an older copy.
select pg_temp.ok('my_jobs: carries every field the app reads', (select bool_and(x ?& array['id','kind','kind_ja','priority','title','status','window_start','window_end','due_at','arrived_at','arrived_how','finished_at','result_note','parts','signed_by','site','customer','address','phone','access_note','open_hours','lon','lat','equipment','model','serial','equipment_id','installed_on','photos','signature_path','report_path','last_visit','history']) from jsonb_array_elements(my_jobs(:'today')) x));
select pg_temp.ok('left over: and announced, with its date', exists (select 1 from my_instructions() where body like '作業が入りました：【緊急】%月%日 23:40%（夜の緊急）'), (select string_agg(body, '|') from my_instructions()));
select pg_temp.ok('notice: a visit with only a deadline says the day', exists (select 1 from my_instructions() where body like '作業が入りました：%月%日 17:00まで %（翌日まで）'));
select pg_temp.as_user(:A);
select pg_temp.ok('left over: still on the office''s page today', day_jobs(:'today')::text like '%夜の緊急%');
select pg_temp.ok('week: counts match the day pages', (select bool_and(n = (select count(*) from jsonb_array_elements(day_jobs(day)) x where x->>'status' <> 'cancelled')
  and open = (select count(*) from jsonb_array_elements(day_jobs(day)) x where x->>'status' = 'open')) from job_days(:'today'::date, 3)), (select string_agg(day || ':' || n || '/' || open, ' ') from job_days(:'today'::date, 3)));
select pg_temp.as_user(:B);
select pg_temp.ok('left over: the driver can finish it', pg_temp.run(format('select report_job(%L, ''done'')', :'n36')) = 'ok');
select pg_temp.ok('left over: once done it stays on today''s list, as done', exists (select 1 from jsonb_array_elements(my_jobs(:'today')) x where x->>'title' = '夜の緊急' and x->>'status' = 'done'));
select pg_temp.ok('left over: and does not come back tomorrow', not exists (select 1 from jsonb_array_elements(my_jobs(:'today'::date + 1)) x where x->>'title' = '夜の緊急'));
select pg_temp.ok('week: a driver gets nothing', not exists (select 1 from job_days(:'today'::date, 7)) and pg_temp.fails(format('select vans_for_job(%L)', :'k36')));
select pg_temp.as_user(:A);
select create_job((select id from locations where kind is not null order by name limit 1), 'repair', '四日後', 'scheduled', (:'today'::date + 3 + time '10:00') at time zone 'Asia/Tokyo', (:'today'::date + 3 + time '10:30') at time zone 'Asia/Tokyo') as f38 \gset
select pg_temp.ok('vans: a clash on that day is named and put last', (select v->>'clash' is not null and (v->>'n')::int > 0 from jsonb_array_elements(vans_for_job(:'f38')) v where v->>'vehicle_id' = :'vana'), vans_for_job(:'f38')::text);
select pg_temp.as_user(:C);
select pg_temp.ok('vans: another company cannot', pg_temp.fails(format('select vans_for_job(%L)', :'f38')));
reset role;

-- 0039: a whole coming day
select pg_temp.as_user(:A); set role authenticated;
select create_job((select id from locations where external_id = 'P1'), 'repair', '一括' || g, 'scheduled', (:'today'::date + 6 + time '09:00' + make_interval(mins => 30 * g)) at time zone 'Asia/Tokyo',
  (:'today'::date + 6 + time '10:00' + make_interval(mins => 30 * g)) at time zone 'Asia/Tokyo') from generate_series(1, 4) g;
select assign_day(:'today'::date + 6) as p39 \gset
select pg_temp.ok('day plan: every visit is placed or listed as left', jsonb_array_length(:'p39'::jsonb->'assigned') + jsonb_array_length(:'p39'::jsonb->'left') = 4 and jsonb_array_length(:'p39'::jsonb->'assigned') > 0, :'p39');
select pg_temp.ok('day plan: looking changes nothing', (select bool_and(status = 'open' and vehicle_id is null) from jobs where title like '一括%'));
select assign_day(:'today'::date + 6, true) as s39 \gset
select pg_temp.ok('day plan: saving does what was shown', (:'s39'::jsonb->'assigned') = (:'p39'::jsonb->'assigned') and (select count(*) from jobs where title like '一括%' and status = 'assigned') = jsonb_array_length(:'p39'::jsonb->'assigned'));
reset role;
select pg_temp.ok('day plan: every van reaches all its visits in time', (select bool_and(van_late(v.id, van_driver(v.id), :'today'::date + 6, null, false) = 0) from vehicles v where v.company_id = (select company_id from members where user_id = :A)));
select pg_temp.as_user(:A); set role authenticated;
select pg_temp.ok('day plan: nothing is saved if it changed since the preview', pg_temp.fails(format('select assign_day(%L, true, %L)', :'today'::date + 6, '[{"id":"x","vehicle_id":"y","start":null}]')));
-- 午前中 for everyone: one van does several, one after another
select create_job((:'p37'::uuid[])[g], 'inspection', '午前中' || g, 'scheduled', (:'today'::date + 12 + time '09:00') at time zone 'Asia/Tokyo', (:'today'::date + 12 + time '12:00') at time zone 'Asia/Tokyo') from generate_series(2, 3) g;
select create_job((:'p37'::uuid[])[2], 'repair', '午前中4', 'scheduled', (:'today'::date + 12 + time '09:00') at time zone 'Asia/Tokyo', (:'today'::date + 12 + time '10:00') at time zone 'Asia/Tokyo');
reset role; update vehicles set rest_days = array[extract(dow from :'today'::date + 12)::smallint] where company_id = (select company_id from members where user_id = :A) and id <> :'vana'; set role authenticated;
select assign_day(:'today'::date + 12) as w39 \gset
select pg_temp.ok('day plan: a wide window holds several visits', jsonb_array_length(:'w39'::jsonb->'assigned') >= 2, :'w39');
select pg_temp.ok('day plan: a van on its day off gets nothing', (select bool_and((v->>'vehicle_id')::uuid = :'vana') from jsonb_array_elements(:'w39'::jsonb->'assigned') v));
reset role; update vehicles set rest_days = array[extract(dow from :'today'::date + 12)::smallint] where company_id = (select company_id from members where user_id = :A); set role authenticated;
select pg_temp.ok('day plan: everybody off says so', (select jsonb_array_length(x->'assigned') = 0 and x->'left'->0->>'why' = 'nobody' from assign_day(:'today'::date + 12) x));
reset role; update vehicles set rest_days = '{0}' where company_id = (select company_id from members where user_id = :A); set role authenticated;
select pg_temp.ok('day plan: not for today', pg_temp.fails(format('select assign_day(%L)', :'today'::date)));
select pg_temp.as_user(:B);
select pg_temp.ok('day plan: a driver cannot', pg_temp.fails(format('select assign_day(%L)', :'today'::date + 6)));
select pg_temp.as_user(:C);
select pg_temp.ok('day plan: another company sees none of it', (select jsonb_array_length(x->'assigned') + jsonb_array_length(x->'left') = 0 from assign_day(:'today'::date + 6) x));
reset role;

-- 0037/0038 again (reviewer): a long job in a short window, back-to-back repairs, lunch; 0040 adds and never overwrites
select pg_temp.as_user(:A); set role authenticated;
select create_job((:'p37'::uuid[])[2], 'install', '長い設置', 'scheduled', (:'today'::date + 15 + time '09:00') at time zone 'Asia/Tokyo', (:'today'::date + 15 + time '10:00') at time zone 'Asia/Tokyo') as i40 \gset
select assign_job(:'i40', :'vana') is not null;
reset role; update jobs set status = 'cancelled' where location_id = (:'p37'::uuid[])[3] and kind = 'inspection'; set role authenticated;
select pg_temp.ok('plan: a long job in a short window keeps its real time', (select (v->>'start')::timestamptz >= (:'today'::date + 15 + time '11:20') at time zone 'Asia/Tokyo'
  from jsonb_array_elements(plan_inspections((:'p37'::uuid[])[3:3], :'today'::date + 15, '09:30', :'vana')->'visits') v));
select create_job((:'p37'::uuid[])[2], 'repair', '続き' || g, 'scheduled', (:'today'::date + 16 + make_interval(hours => 10 + g)) at time zone 'Asia/Tokyo', (:'today'::date + 16 + make_interval(hours => 11 + g)) at time zone 'Asia/Tokyo') from generate_series(1, 2) g;
reset role; update vehicles set rest_days = array[extract(dow from :'today'::date + 16)::smallint] where company_id = (select company_id from members where user_id = :A) and id <> :'vana'; update vehicles set rest_days = '{}' where id = :'vana'; set role authenticated;
select assign_day(:'today'::date + 16) as b40 \gset
select pg_temp.ok('day plan: back-to-back repairs at one place fit', jsonb_array_length(:'b40'::jsonb->'assigned') = 2, :'b40');
select pg_temp.ok('day plan: says when lunch is squeezed out', jsonb_array_length(:'b40'::jsonb->'no_lunch') = 0, :'b40');
select create_job((:'p37'::uuid[])[2], 'repair', '続き3', 'scheduled', (:'today'::date + 16 + time '13:00') at time zone 'Asia/Tokyo', (:'today'::date + 16 + time '14:00') at time zone 'Asia/Tokyo');
select pg_temp.ok('day plan: three in a row over noon is noted', (select jsonb_array_length(x->'no_lunch') = 1 from assign_day(:'today'::date + 16) x), (assign_day(:'today'::date + 16))::text);
select add_site('{"name":"手入力の店","code":"H-1","address":"品川区1-1","lat":35.61,"lng":139.73}') as h40 \gset
select pg_temp.ok('add customer: saved with its position', (select name = '手入力の店' and external_id = 'H-1' and kind = 'その他' and inspect_months = 3 from locations where id = :'h40'));
select pg_temp.ok('add customer: a used code is refused and nothing changes', pg_temp.fails($$select add_site('{"name":"別の店","code":"H-1","address":"港区2-2","lat":35.7,"lng":139.8}')$$) and (select name = '手入力の店' from locations where id = :'h40'));
select pg_temp.ok('add customer: same name and address refused', pg_temp.fails($$select add_site('{"name":"手入力の店","address":"品川区1-1","lat":35.7,"lng":139.8}')$$));
select pg_temp.as_user(:B);
select pg_temp.ok('add customer: a driver cannot', pg_temp.fails($$select add_site('{"name":"x店","lat":35.7,"lng":139.8}')$$));
reset role; update vehicles set rest_days = '{0}' where company_id = (select company_id from members where user_id = :A);

-- 0041: night shifts
select driver_id as nd, vehicle_id as nv, company_id as nc from checks where driver_id is not null and company_id = (select company_id from members where user_id = :A) limit 1 \gset
select pg_temp.as_user(:A); reset role;
begin;
set local session_replication_role = replica;
delete from checks where driver_id = :'nd'; delete from drives where driver_id = :'nd'; delete from alerts where driver_id = :'nd';
insert into checks(company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, method, inspection_ok)
select :'nc', :'nv', :'nd', k::check_kind, (:'today'::date - g + t::time) at time zone 'Asia/Tokyo', 0, 'in_person', true from (values
 (6, 'pre', '22:30'), (5, 'post', '00:40'), (5, 'pre', '08:30'),   -- night, then a day shift with no post
 (4, 'pre', '22:30'), (3, 'post', '08:00'),                       -- drive ends 00:30, forgotten until the morning
 (2, 'pre', '23:00'), (1, 'post', '06:30')) x(g, k, t);           -- drive ends 06:00
insert into drives(client_id, company_id, vehicle_id, driver_id, started_at, ended_at, distance_m)
select gen_random_uuid(), :'nc', :'nv', :'nd', (:'today'::date - g + a::time) at time zone 'Asia/Tokyo', (:'today'::date - g + 1 + b::time) at time zone 'Asia/Tokyo', 30000
from (values (6, '22:31', '00:39'), (4, '22:31', '00:30'), (2, '23:01', '06:00')) x(g, a, b);
create temp table n41 as
select (select missing is null and to_char(post_at at time zone 'Asia/Tokyo', 'HH24:MI') = '00:40' from driver_day_status_for(:'today'::date - 6, :'nc') where driver_id = :'nd') a,
       (select missing = 'post' from driver_day_status_for(:'today'::date - 5, :'nc') where driver_id = :'nd') b,
       (select missing = 'post' from driver_day_status_for(:'today'::date - 4, :'nc') where driver_id = :'nd') c,
       (select missing is null from driver_day_status_for(:'today'::date - 2, :'nc') where driver_id = :'nd') d,
       (select array_agg(day order by day) = array[:'today'::date - 5, :'today'::date - 4] from missing_post_checks(:'today'::date - 6, :'today'::date - 1) where driver_id = :'nd') e,
       shift_post_due((:'today'::date + time '22:30') at time zone 'Asia/Tokyo') = (:'today'::date + 1 + time '08:30') at time zone 'Asia/Tokyo'
         and shift_post_due((:'today'::date + time '08:30') at time zone 'Asia/Tokyo') = (:'today'::date + time '22:00') at time zone 'Asia/Tokyo' f;
select raise_missing_post_alerts() \g /dev/null
alter table n41 add g bool; update n41 set g = (select count(*) = 2 from alerts where driver_id = :'nd' and kind = 'missing_check');
-- the sweep's alert for the night closes when the check arrives after midnight
delete from checks where driver_id = :'nd' and kind = 'post' and checked_at < (:'today'::date - 4)::timestamp at time zone 'Asia/Tokyo';
delete from checks where driver_id = :'nd' and kind = 'pre' and checked_at > (:'today'::date - 5)::timestamp at time zone 'Asia/Tokyo';
insert into check_reminders(company_id, driver_id, day, kind, step) values (:'nc', :'nd', :'today'::date - 6, 'post', 'manager') returning id as nr \gset
insert into alerts(company_id, kind, vehicle_id, driver_id, ref_id, title, body) values (:'nc', 'missing_check', :'nv', :'nd', :'nr', 'x', 'x');
set local session_replication_role = origin; alter table checks disable trigger user; alter table checks enable trigger checks_close_missing;
insert into checks(company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, method, inspection_ok)
values (:'nc', :'nv', :'nd', 'post', (:'today'::date - 5 + time '00:40') at time zone 'Asia/Tokyo', 0, 'in_person', true);
alter table n41 add h bool; update n41 set h = (select resolved_at is not null from alerts where ref_id = :'nr');
-- the same for a check at 6:30 that arrives before the drive's end
delete from checks where driver_id = :'nd' and checked_at > (:'today'::date - 2)::timestamp at time zone 'Asia/Tokyo' and kind = 'post';
insert into checks(company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, method, inspection_ok)
values (:'nc', :'nv', :'nd', 'pre', (:'today'::date - 2 + time '23:00') at time zone 'Asia/Tokyo', 0, 'in_person', true);
update drives set ended_at = null where driver_id = :'nd' and started_at > (:'today'::date - 2)::timestamp at time zone 'Asia/Tokyo';
insert into check_reminders(company_id, driver_id, day, kind, step) values (:'nc', :'nd', :'today'::date - 2, 'post', 'manager') returning id as nr2 \gset
insert into alerts(company_id, kind, vehicle_id, driver_id, ref_id, title, body) values (:'nc', 'missing_check', :'nv', :'nd', :'nr2', 'x', 'x');
insert into checks(company_id, vehicle_id, driver_id, kind, checked_at, alcohol_mg_per_l, method, inspection_ok)
values (:'nc', :'nv', :'nd', 'post', (:'today'::date - 1 + time '06:30') at time zone 'Asia/Tokyo', 0, 'in_person', true);
alter table n41 add i bool; update n41 set i = (select resolved_at is not null from alerts where ref_id = :'nr2');
select row_to_json(n41)::text as n41 from n41 \gset
rollback;
select pg_temp.ok('night: ' || v, (:'n41'::json->>k)::bool, :'n41') from (values
 ('a', 'a check at 0:40 closes the night before'), ('b', 'and does not count for the next day shift'), ('c', 'one forgotten until the morning is still missing'),
 ('d', 'a night drive until 6:00, checked at 6:30, is fine'), ('e', 'the office list shows only the two real gaps'), ('f', 'work begun after 22:00 is not reported at once'),
 ('g', 'alerts only for the two real gaps'), ('h', 'the open alert closes after midnight'), ('i', 'also at 6:30, before the drive end arrives')) x(k, v);

-- ================= result =================
\pset tuples_only off
select n, name, left(detail, 900) as detail from r where not ok order by n;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from r;
do $$ begin if exists (select 1 from r where not ok) then raise exception 'SQL TESTS FAILED: %', (select count(*) from r where not ok); end if; end $$;
