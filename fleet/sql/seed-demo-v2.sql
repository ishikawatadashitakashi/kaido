-- Kaidō Fleet: sample month v2, driven on real Shinagawa streets (made by tools/seedgen/gen.py).
-- The data itself comes from fleet/demo-data.json; fleet/demo.html sends it here one day at a time,
-- signed in as a manager. Everything is made up: vans, drivers, checks, drives.
-- Safe to run more than once.

create or replace function fleet_demo2_clear() returns text
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); vs uuid[]; n int;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select array_agg(id) into vs from vehicles where company_id = co and (model = 'サンプル' or plate like '品川 480 さ %');
  if vs is null then
    delete from members m where m.company_id = co and m.role = 'driver'
      and not exists (select 1 from auth.users u where u.id = m.user_id)
      and not exists (select 1 from checks c where c.driver_id = m.user_id)
      and not exists (select 1 from drives d where d.driver_id = m.user_id);
    delete from members m where m.company_id = co and m.display_name = '高橋 誠（サンプル）'
      and not exists (select 1 from auth.users u where u.id = m.user_id);
    delete from locations where company_id = co and (name like '%丁目 自販機%' or name ~ '^S-[0-9]{3} ' or external_id ~ '^C-[0-9]{4}$');
    return 'done';
  end if;
  -- drives go in small batches (each takes its GPS points with it) so no call runs long
  delete from drives where id in (select id from drives where vehicle_id = any(vs) limit 25);
  get diagnostics n = row_count;
  if n > 0 then return 'more'; end if;
  delete from alerts where vehicle_id = any(vs);
  delete from alerts where company_id = co and kind::text = 'location' and driver_id in (select driver_id from checks where vehicle_id = any(vs));
  delete from incidents where vehicle_id = any(vs);
  delete from speed_events where vehicle_id = any(vs);
  delete from daily_reports where vehicle_id = any(vs);
  delete from fuel_logs where vehicle_id = any(vs);
  delete from stops where vehicle_id = any(vs);
  delete from check_corrections where check_id in (select id from checks where vehicle_id = any(vs));
  delete from checks where vehicle_id = any(vs);
  delete from detectors where company_id = co and model like '%（サンプル）';
  delete from safety_managers where company_id = co and name = '高橋 誠（サンプル）';
  delete from vehicles where id = any(vs);
  return 'more';
end $$;

create or replace function fleet_demo2_begin(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  co uuid := my_company(); ofc uuid; day0 date := (now() at time zone 'Asia/Tokyo')::date;
  vans jsonb := '[]'; drivers jsonb := '[]'; locs jsonb := '[]'; ports jsonb := '[]'; x jsonb; i int; nid uuid; did uuid; dep uuid := gen_random_uuid(); n2 uuid;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if exists (select 1 from vehicles where company_id = co and model = 'サンプル') then raise exception '先に消してください'; end if;
  select offices.id into ofc from offices where company_id = co order by created_at limit 1;
  update offices set name = '品川営業所', depot = st_point((p->'depot'->>0)::float8, (p->'depot'->>1)::float8)::geography where offices.id = ofc;
  for x, i in select e, o from jsonb_array_elements(p->'machines') with ordinality t(e, o) loop
    insert into locations (company_id, office_id, name, position, radius_m)
    values (co, ofc, x->>2, st_point((x->>0)::float8, (x->>1)::float8)::geography, 60) returning locations.id into nid;
    locs := locs || to_jsonb(nid);
  end loop;
  for x in select e from jsonb_array_elements(p->'vans') t(e) loop
    insert into vehicles (company_id, office_id, name, plate, ink, model, odometer_km, shaken_due, periodic_inspection_due, insurance_due, rest_days)
    values (co, ofc, x->>'name', x->>'plate', x->>'ink', 'サンプル', (x->>'odo')::numeric,
            day0 + (x->>'shaken')::int, day0 + (x->>'periodic')::int, day0 + (x->>'insurance')::int,
            coalesce((select array_agg(e::smallint) from jsonb_array_elements_text(x->'rest') e), '{0}'))
    returning vehicles.id into nid;
    did := gen_random_uuid();
    insert into members (user_id, company_id, office_id, role, display_name) values (did, co, ofc, 'driver', x->>'driver');
    vans := vans || to_jsonb(nid); drivers := drivers || to_jsonb(did);
  end loop;
  -- 安全運転管理者 register (you, plus a sample deputy) and two office detectors
  if not exists (select 1 from safety_managers where company_id = co and user_id = auth.uid()) then
    insert into safety_managers (company_id, office_id, user_id, name, role, appointed_on, notified_on)
    select co, ofc, auth.uid(), display_name, 'manager', day0 - 400, day0 - 392 from members where user_id = auth.uid();
  end if;
  -- the deputy is a sample manager account, so the checks they confirm carry their name
  insert into members (user_id, company_id, office_id, role, display_name) values (dep, co, ofc, 'manager', '高橋 誠（サンプル）');
  insert into safety_managers (company_id, office_id, user_id, name, role, appointed_on, notified_on)
  values (co, ofc, dep, '高橋 誠（サンプル）', 'deputy', day0 - 200, day0 - 191);
  insert into detectors (company_id, office_id, name, model, serial, bought_on, checked_on, sensor_due, max_uses, kind)
  values (co, ofc, '事務所 1号機', 'ALC-PRO II（サンプル）', 'AP2-30418', day0 - 380, day0 - 3, day0 + 40, null, 'office')
  returning detectors.id into nid;
  insert into detectors (company_id, office_id, name, model, serial, bought_on, checked_on, sensor_due, max_uses, kind)
  values (co, ofc, '事務所 2号機', 'ALC-PRO II（サンプル）', 'AP2-30422', day0 - 380, day0 - 3, day0 + 40, null, 'office')
  returning detectors.id into n2;
  -- a portable detector rides in every van for 直行・直帰 days
  for x, i in select e, o from jsonb_array_elements(vans) with ordinality t(e, o) loop
    insert into detectors (company_id, office_id, name, model, serial, bought_on, checked_on, sensor_due, max_uses, kind, vehicle_id)
    select co, ofc, v.name || ' 携帯', 'ALC-mini（サンプル）', 'AM-' || (51200 + i * 37)::text, day0 - 300, day0 - 1 - (i % 5)::int, day0 + 60 + i * 9, 1000, 'portable', v.id
    from vehicles v where v.id = (x #>> '{}')::uuid
    returning detectors.id into did;
    ports := ports || to_jsonb(did);
  end loop;
  return jsonb_build_object('vans', vans, 'drivers', drivers, 'locs', locs, 'det', nid, 'det2', n2, 'port', ports, 'dep', dep);
end $$;

create or replace function fleet_demo2_day(p jsonb, ids jsonb) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare
  co uuid := my_company(); mgr uuid := auth.uid();
  d int := (p->>'d')::int; day0 date := (now() at time zone 'Asia/Tokyo')::date;
  base timestamptz := ((day0 - (p->>'d')::int)::timestamp) at time zone 'Asia/Tokyo';
  r jsonb; s jsonb; e jsonb; v int; van uuid; drv uuid; dr uuid; ch uuid; t0 timestamptz;
  note text; key text; made int := 0; nstops int; p0 jsonb; depot geography;
  det uuid := (ids->>'det')::uuid; det2 uuid := coalesce((ids->>'det2')::uuid, (ids->>'det')::uuid);
  dep uuid := (ids->>'dep')::uuid; mname text := (select display_name from members where user_id = auth.uid());
  cutoff int; ts int[]; detv uuid; cby uuid; cname text; crole text; cdelay interval; pend_pre boolean; pend_post boolean;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  perform set_config('fleet.seeding', 'on', true);
  select o.depot into depot from offices o where o.company_id = co order by created_at limit 1;
  -- today: the two most recent checks are still waiting for the manager, everything earlier was confirmed within minutes
  select array_agg(q.sec order by q.sec desc) into ts from (
    select (x->>'pre')::int sec from jsonb_array_elements(p->'runs') t(x)
    union all select (x->>'post')::int from jsonb_array_elements(p->'runs') t(x) where (x->>'alc')::numeric = 0) q
  where base + make_interval(secs => q.sec) <= now();
  cutoff := case when d = 0 then coalesce(ts[2], ts[1], 2147483647) else 2147483647 end;
  for r in select x from jsonb_array_elements(p->'runs') t(x) loop
    v := (r->>'v')::int; van := (ids->'vans'->>v)::uuid; drv := (ids->'drivers'->>v)::uuid;
    t0 := base + make_interval(secs => (r->>'pre')::int);
    continue when t0 > now();
    note := r->>'insp';
    key := case when note like '%空気圧%' then 'tyres' when note like '%ウォッシャー%' then 'fluids' when note like '%ランプ%' then 'lights'
                when note like '%ワイパー%' then 'wipers' when note like '%ミラー%' then 'mirrors' else 'warning' end;
    ch := gen_random_uuid();
    detv := case when (r->>'method') = 'in_person' then case when v % 2 = 0 then det else det2 end else (ids->'port'->>v)::uuid end;
    -- two people confirm: mostly the deputy (高橋), sometimes you; always within 1-5 minutes
    if dep is not null and (v + d) % 3 <> 0 then cby := dep; cname := '高橋 誠（サンプル）'; crole := '副安全運転管理者';
    else cby := mgr; cname := mname; crole := '安全運転管理者'; end if;
    cdelay := make_interval(mins => ((v * 7 + d) % 5) + 1);
    pend_pre := (r->>'pre')::int >= cutoff; pend_post := (r->>'post')::int >= cutoff;
    insert into checks (id, company_id, vehicle_id, driver_id, kind, checked_at, method, alcohol_mg_per_l, feeling_ok, inspection, inspection_ok, confirmed_by, confirmed_at, instruction,
                        detector_id, confirmed_role, confirmed_name, confirm_method, created_at)
    values (ch, co, van, drv, 'pre', t0, (r->>'method')::check_method, (r->>'alc')::numeric, true,
            case when note is null then '{}'::jsonb else jsonb_build_object(key, 'ng', 'note', note) end, note is null,
            case when not pend_pre then cby end, case when not pend_pre then t0 + cdelay end,
            case when (r->>'alc')::numeric > 0 and not pend_pre then '本日の運転禁止。帰宅を指示。'
                 when note is not null and not pend_pre then '出発前に整備担当が確認、運行可。' end,
            detv,
            case when not pend_pre then crole end, case when not pend_pre then cname end, case when not pend_pre then (r->>'method')::check_method end, t0);
    if (r->>'alc')::numeric > 0 then
      if not pend_pre then update vehicles set locked_reason = null, locked_at = null where id = van; end if;
      made := made + 1;
      continue;
    end if;

    dr := gen_random_uuid(); p0 := r->'p0';
    insert into drives (id, company_id, vehicle_id, driver_id, client_id, started_at, ended_at, distance_m)
    values (dr, co, van, drv, dr, base + make_interval(secs => (p0->>0)::int), base + make_interval(secs => (r->>'back')::int), (r->>'meters')::numeric);

    insert into drive_points (drive_id, t, position, speed_kmh, h_accuracy_m)
    select dr, base + make_interval(secs => (p0->>0)::int + sum(u.dt) over w),
           st_point(((p0->>1)::bigint + sum(u.dx) over w) / 1e6, ((p0->>2)::bigint + sum(u.dy) over w) / 1e6)::geography,
           u.sp, 5 + (u.i % 7)
    from unnest(array(select jsonb_array_elements_text(r->'dt')::int), array(select jsonb_array_elements_text(r->'dx')::bigint),
                array(select jsonb_array_elements_text(r->'dy')::bigint), array(select jsonb_array_elements_text(r->'sp')::real))
         with ordinality u(dt, dx, dy, sp, i)
    window w as (order by u.i)
    on conflict do nothing;

    update drives set route = (select st_simplify(st_makeline(position::geometry order by t), 0.00003)::geography from drive_points where drive_id = dr)
    where id = dr;

    nstops := 0;
    for s in select x from jsonb_array_elements(r->'stops') t(x) loop
      insert into stops (drive_id, company_id, vehicle_id, driver_id, location_id, position, arrived_at, left_at)
      values (dr, co, van, drv,
              case when (s->>0)::int >= 0 then (ids->'locs'->>((s->>0)::int))::uuid end,
              coalesce((select position from drive_points where drive_id = dr and t >= base + make_interval(secs => (s->>1)::int) order by t limit 1), depot),
              base + make_interval(secs => (s->>1)::int), base + make_interval(secs => (s->>2)::int));
      if (s->>0)::int >= 0 then nstops := nstops + 1; end if;
    end loop;

    for e in select x from jsonb_array_elements(r->'speed') t(x) loop
      insert into speed_events (company_id, drive_id, vehicle_id, driver_id, started_at, ended_at, road_name, limit_kmh, max_speed_kmh, path)
      select co, dr, van, drv, min(q.t), max(q.t), e->>'road', (e->>'limit')::int, (e->>'max')::real,
             st_makeline(q.position::geometry order by q.t)::geography
      from (select t, position from drive_points where drive_id = dr order by t offset (e->>'i0')::int limit (e->>'i1')::int - (e->>'i0')::int + 1) q
      having count(*) > 1;
    end loop;

    insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, method, alcohol_mg_per_l, confirmed_by, confirmed_at,
                        detector_id, confirmed_role, confirmed_name, confirm_method, created_at)
    values (co, van, drv, 'post', base + make_interval(secs => (r->>'post')::int), (r->>'method')::check_method, 0,
            case when not pend_post then cby end, case when not pend_post then base + make_interval(secs => (r->>'post')::int) + cdelay end,
            detv,
            case when not pend_post then crole end, case when not pend_post then cname end, case when not pend_post then (r->>'method')::check_method end, base + make_interval(secs => (r->>'post')::int));

    if jsonb_typeof(r->'fuel') = 'array' then
      insert into fuel_logs (company_id, vehicle_id, driver_id, filled_at, litres, yen, odometer_km)
      values (co, van, drv, base + make_interval(secs => (r->'fuel'->>0)::int), (r->'fuel'->>1)::numeric,
              round((r->'fuel'->>1)::numeric * 174), (r->>'odo_end')::numeric - (r->>'meters')::numeric / 2000);
    end if;

    if jsonb_typeof(r->'plan') = 'object' then
      insert into route_plans (company_id, vehicle_id, day, actual_m, best_m, best_route)
      values (co, van, day0 - d, (r->'plan'->>'actual_m')::numeric, (r->'plan'->>'best_m')::numeric,
              st_makeline(array(select st_point((bp.j->>0)::float8, (bp.j->>1)::float8) from jsonb_array_elements(r->'plan'->'best') bp(j)))::geography)
      on conflict (vehicle_id, day) do nothing;
    end if;

    insert into daily_reports (company_id, vehicle_id, driver_id, day, out_at, back_at, distance_m, stop_count, odometer_start_km, odometer_end_km, note, submitted_at)
    values (co, van, drv, day0 - d, base + make_interval(secs => (p0->>0)::int), base + make_interval(secs => (r->>'back')::int),
            (r->>'meters')::numeric, nstops, round((r->>'odo_end')::numeric - (r->>'meters')::numeric / 1000), (r->>'odo_end')::numeric,
            coalesce(r->>'note', case when (v + d) % 9 = 0 then '補充完了。コイン詰まり1台、対応済み。' when (v + d) % 13 = 0 then '売切れ多め。次回は多めに積む。' end),
            base + make_interval(secs => (r->>'post')::int) + interval '9 minutes')
    on conflict (driver_id, vehicle_id, day) do nothing;
    made := made + 1;
  end loop;
  return made;
end $$;

create or replace function fleet_demo2_end() returns text
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); mgr uuid := auth.uid(); day0 date := (now() at time zone 'Asia/Tokyo')::date;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  update alerts a set created_at = c.checked_at from checks c where a.ref_id = c.id and a.company_id = co;
  update alerts set resolved_at = created_at + interval '20 minutes', resolved_by = mgr
  where company_id = co and (created_at at time zone 'Asia/Tokyo')::date < day0 and resolved_at is null;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body, created_at)
  select co, 'speeding', se.vehicle_id, se.driver_id, se.id,
         format('%s %s %s km/h（制限%s）', v.name, se.road_name, round(se.max_speed_kmh), se.limit_kmh),
         format('%s から %s 秒超過', to_char(se.started_at at time zone 'Asia/Tokyo', 'HH24:MI'), extract(epoch from se.ended_at - se.started_at)::int),
         se.started_at
  from speed_events se join vehicles v on v.id = se.vehicle_id
  where se.company_id = co and not exists (select 1 from alerts a where a.ref_id = se.id);
  update alerts set resolved_at = created_at + interval '1 hour', resolved_by = mgr
  where company_id = co and kind = 'speeding' and (created_at at time zone 'Asia/Tokyo')::date < day0 and resolved_at is null;
  return 'ok';
end $$;

revoke execute on function fleet_demo2_clear(), fleet_demo2_begin(jsonb), fleet_demo2_day(jsonb, jsonb), fleet_demo2_end() from public, anon;
grant execute on function fleet_demo2_clear(), fleet_demo2_begin(jsonb), fleet_demo2_day(jsonb, jsonb), fleet_demo2_end() to authenticated;
