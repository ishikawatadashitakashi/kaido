-- Kaidō Fleet 0006: route suggestions (same stops, better order), analysis charts, vans sorted by number.
-- Safe to run more than once.

-- The best order of a van-day's own stops, on roads. Today filled by the planner (sample: tools/seedgen);
-- later by the server's route model once months of drives are in.
create table if not exists route_plans (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles on delete cascade,
  day date not null,
  actual_m numeric not null,          -- the driven order, same depot reload, no fuel detour
  best_m numeric not null,
  best_route geography(linestring),
  created_at timestamptz not null default now(),
  unique (vehicle_id, day)
);
alter table route_plans enable row level security;
drop policy if exists mgr_read on route_plans;
create policy mgr_read on route_plans for select using (company_id = my_company() and is_manager());

-- Natural van order: 3号車 before 11号車.
create or replace function van_no(name text) returns int language sql immutable as
$$ select coalesce(nullif(regexp_replace(name, '\D', '', 'g'), '')::int, 999999) $$;

-- Re-create day_board with numeric order (body as in 0005).
create or replace function day_board(p_day date)
returns table (vehicle_id uuid, vehicle text, plate text, ink text, locked_reason text,
               driver_id uuid, driver text, pre_at timestamptz, pre_alcohol numeric, inspection_ok boolean,
               post_at timestamptz, post_alcohol numeric, distance_m_today numeric, rest boolean,
               report_id uuid, stop_count int, out_at timestamptz, back_at timestamptz,
               submitted_at timestamptz, approved_at timestamptz, note text)
language sql stable security invoker set search_path = public as $$
  select v.id, v.name, v.plate, v.ink, v.locked_reason,
         pre.driver_id, m.display_name,
         pre.checked_at, pre.alcohol_mg_per_l, pre.inspection_ok,
         post.checked_at, post.alcohol_mg_per_l,
         (select coalesce(sum(distance_m),0) from drives d where d.vehicle_id = v.id
            and (d.started_at at time zone 'Asia/Tokyo')::date = p_day),
         pre.checked_at is null and extract(dow from p_day)::smallint = any(v.rest_days),
         r.id, r.stop_count, r.out_at, r.back_at, r.submitted_at, r.approved_at, r.note
  from vehicles v
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'pre'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) pre on true
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'post'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) post on true
  left join lateral (select * from daily_reports dr where dr.vehicle_id = v.id and dr.day = p_day
    order by submitted_at desc nulls last limit 1) r on true
  left join members m on m.user_id = pre.driver_id
  order by van_no(v.name), v.name
$$;

-- Per-van figures. drive_h = shift time minus every stop (visits, lunch, depot, fuel).
create or replace function van_stats(p_from date, p_to date)
returns table (vehicle_id uuid, vehicle text, ink text, days int, km numeric, drive_h numeric,
               stops int, stops_per_h numeric, dwell_min numeric, km_per_stop numeric, speeding int)
language sql stable security invoker set search_path = public as $$
  with d as (
    select vehicle_id, count(distinct (started_at at time zone 'Asia/Tokyo')::date) days, sum(distance_m) / 1000 km
    from drives where (started_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1),
  s as (
    select vehicle_id,
           count(*) filter (where location_id is not null) n,
           avg(extract(epoch from (left_at - arrived_at)) / 60) filter (where location_id is not null) dwell,
           sum(extract(epoch from (left_at - arrived_at))) / 3600 park_h
    from stops where (arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1),
  w as (
    select vehicle_id, sum(extract(epoch from (back_at - out_at))) / 3600 shift_h
    from daily_reports where day between p_from and p_to group by 1),
  sp as (
    select vehicle_id, count(*) n from speed_events
    where (started_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1)
  select v.id, v.name, v.ink, coalesce(d.days,0)::int, round(coalesce(d.km,0),1),
         round(greatest(coalesce(w.shift_h,0) - coalesce(s.park_h,0), 0), 1),
         coalesce(s.n,0)::int,
         round(coalesce(s.n,0) / nullif(w.shift_h,0), 2),
         round(coalesce(s.dwell,0), 1),
         round(coalesce(d.km,0) / nullif(s.n,0), 2),
         coalesce(sp.n,0)::int
  from vehicles v
  left join d on d.vehicle_id = v.id left join s on s.vehicle_id = v.id
  left join w on w.vehicle_id = v.id left join sp on sp.vehicle_id = v.id
  order by van_no(v.name), v.name
$$;

-- km per day per van, for the stacked chart.
create or replace function van_days(p_from date, p_to date)
returns table (day date, vehicle_id uuid, vehicle text, ink text, km numeric)
language sql stable security invoker set search_path = public as $$
  select (d.started_at at time zone 'Asia/Tokyo')::date, v.id, v.name, v.ink, round(sum(d.distance_m) / 1000, 1)
  from drives d join vehicles v on v.id = d.vehicle_id
  where (d.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to
  group by 1, 2, 3, 4 order by 1, van_no(v.name)
$$;

-- Where vans stand longest (visits only).
create or replace function park_spots(p_from date, p_to date)
returns table (name text, lon float8, lat float8, visits int, total_min int, avg_min numeric)
language sql stable security invoker set search_path = public, extensions as $$
  select l.name, st_x(l.position::geometry), st_y(l.position::geometry), count(*)::int,
         round(sum(extract(epoch from (s.left_at - s.arrived_at))) / 60)::int,
         round(avg(extract(epoch from (s.left_at - s.arrived_at))) / 60, 1)
  from stops s join locations l on l.id = s.location_id
  where (s.arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to and s.left_at is not null
  group by l.id order by 5 desc limit 40
$$;

-- Route suggestions with the most to gain first.
create or replace function route_plans_list(p_from date, p_to date)
returns table (vehicle_id uuid, vehicle text, ink text, day date, actual_m numeric, best_m numeric, saving_m numeric)
language sql stable security invoker set search_path = public as $$
  select v.id, v.name, v.ink, rp.day, rp.actual_m, rp.best_m, rp.actual_m - rp.best_m
  from route_plans rp join vehicles v on v.id = rp.vehicle_id
  where rp.day between p_from and p_to and rp.actual_m - rp.best_m > 300
  order by rp.actual_m - rp.best_m desc
$$;

-- One suggestion with both lines, for the before/after map.
create or replace function route_plan_detail(p_vehicle uuid, p_day date) returns json
language sql stable security invoker set search_path = public, extensions as $$
  select json_build_object(
    'actual', (select json_agg(st_asgeojson(d.route::geometry)::json) from drives d
               where d.vehicle_id = p_vehicle and (d.started_at at time zone 'Asia/Tokyo')::date = p_day and d.route is not null),
    'best', st_asgeojson(rp.best_route::geometry)::json,
    'actual_m', rp.actual_m, 'best_m', rp.best_m)
  from route_plans rp where rp.vehicle_id = p_vehicle and rp.day = p_day
$$;

grant execute on function van_no(text), day_board(date), van_stats(date, date), van_days(date, date),
  park_spots(date, date), route_plans_list(date, date), route_plan_detail(uuid, date) to authenticated;
