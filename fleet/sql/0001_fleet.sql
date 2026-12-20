-- Kaidō Fleet: database schema (Supabase Postgres + PostGIS, Tokyo region)
-- Pilot scope: companies, vans, drivers, pre/post-drive checks, drives with raw points,
-- stops, daily reports, fuel, speeding events, alerts. Row-level security per company.

create extension if not exists postgis;

-- ---------- Companies and people ----------

create table companies (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  invite_code text not null unique default upper(substr(md5(random()::text), 1, 8)),
  created_at timestamptz not null default now()
);

create table offices (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  name text not null,
  depot geography(point) ,
  created_at timestamptz not null default now()
);

create type member_role as enum ('driver', 'manager', 'admin');

create table members (
  user_id uuid primary key,                       -- auth.users.id
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  role member_role not null default 'driver',
  display_name text not null,
  created_at timestamptz not null default now()
);
create index on members (company_id);

-- ---------- Vehicles ----------

create table vehicles (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  name text not null,                 -- 4号車
  plate text,                         -- 品川 480 あ 12-34
  ink text not null default '#2F5D8A',-- map colour
  model text,
  frame_number text,                  -- from 車検証 QR
  shaken_due date,                    -- 車検 expiry
  periodic_inspection_due date,       -- 12-month inspection
  insurance_due date,
  odometer_km numeric,
  nfc_tag text unique,
  locked_reason text,                 -- set when a positive alcohol test blocks the van
  locked_at timestamptz,
  created_at timestamptz not null default now()
);
create index on vehicles (company_id);

-- Saved places such as vending machines
create table locations (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  name text not null,
  external_id text,                   -- e.g. machine number
  position geography(point) not null,
  radius_m int not null default 60,
  created_at timestamptz not null default now()
);
create index on locations using gist (position);
create index on locations (company_id);

-- ---------- Checks (alcohol + daily inspection) ----------
-- Legal record fields (Road Traffic Act enforcement rules art. 9-10):
-- date/time, driver, checker (manager), vehicle, method, result, instructions. Keep ≥ 1 year.

create type check_kind as enum ('pre', 'post');
create type check_method as enum ('in_person', 'remote_video', 'remote_phone');

create table checks (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  kind check_kind not null,
  checked_at timestamptz not null default now(),
  method check_method not null default 'in_person',
  detector_model text,
  detector_serial text,
  alcohol_mg_per_l numeric(4,2) not null,
  alcohol_detected boolean generated always as (alcohol_mg_per_l > 0) stored,
  face_photo_path text,               -- storage path
  feeling_ok boolean not null default true,
  inspection jsonb not null default '{}'::jsonb,  -- {"brakes":true,"tyres":true,...,"note":"..."}
  inspection_ok boolean not null default true,
  position geography(point),
  confirmed_by uuid references members (user_id),  -- 安全運転管理者 who confirmed
  confirmed_at timestamptz,
  instruction text,                   -- 指示事項
  created_at timestamptz not null default now()
);
create index on checks (company_id, checked_at desc);
create index on checks (driver_id, checked_at desc);

-- ---------- Drives ----------

create table drives (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  client_id uuid unique,              -- id from the phone, makes uploads idempotent
  started_at timestamptz not null,
  ended_at timestamptz,
  distance_m numeric not null default 0,
  route geography(linestring),        -- simplified, for drawing
  created_at timestamptz not null default now()
);
create index on drives (company_id, started_at desc);
create index on drives (vehicle_id, started_at desc);

-- Raw GPS points: kept for speeding checks and route learning
create table drive_points (
  drive_id uuid not null references drives on delete cascade,
  t timestamptz not null,
  position geography(point) not null,
  speed_kmh real,
  heading real,
  h_accuracy_m real,
  primary key (drive_id, t)
);
create index on drive_points using gist (position);

create table stops (
  id uuid primary key default gen_random_uuid(),
  drive_id uuid references drives on delete cascade,
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  location_id uuid references locations,
  position geography(point) not null,
  arrived_at timestamptz not null,
  left_at timestamptz
);
create index on stops (company_id, arrived_at desc);

create table fuel_logs (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  filled_at timestamptz not null default now(),
  litres numeric(6,2) not null,
  yen int,
  odometer_km numeric,
  receipt_photo_path text
);

create table daily_reports (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  day date not null,
  out_at timestamptz,
  back_at timestamptz,
  distance_m numeric,
  stop_count int,
  odometer_start_km numeric,
  odometer_end_km numeric,
  odometer_photo_path text,
  note text,
  submitted_at timestamptz,
  unique (driver_id, vehicle_id, day)
);

-- ---------- Speed limits and speeding ----------

-- Road segments with known limits, imported from OpenStreetMap (maxspeed tags)
create table road_limits (
  id bigserial primary key,
  osm_way_id bigint,
  name text,
  maxspeed_kmh int not null,
  geom geography(linestring) not null
);
create index on road_limits using gist (geom);

create table speed_events (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  drive_id uuid not null references drives on delete cascade,
  vehicle_id uuid not null references vehicles,
  driver_id uuid not null references members (user_id),
  started_at timestamptz not null,
  ended_at timestamptz not null,
  road_name text,
  limit_kmh int not null,
  max_speed_kmh real not null,
  path geography(linestring),
  disputed boolean not null default false,
  coaching_note text
);
create index on speed_events (company_id, started_at desc);

-- ---------- Alerts ----------

create type alert_kind as enum ('alcohol', 'inspection', 'speeding', 'missing_check', 'due_date');

create table alerts (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  kind alert_kind not null,
  vehicle_id uuid references vehicles,
  driver_id uuid references members (user_id),
  ref_id uuid,
  title text not null,
  body text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references members (user_id)
);
create index on alerts (company_id, created_at desc) where resolved_at is null;

-- ---------- Helpers ----------

create or replace function my_company() returns uuid
language sql stable security definer set search_path = public as
$$ select company_id from members where user_id = auth.uid() $$;

create or replace function is_manager() returns boolean
language sql stable security definer set search_path = public as
$$ select exists(select 1 from members where user_id = auth.uid() and role in ('manager','admin')) $$;

-- Join a company with an invite code (first member of a new company becomes admin via create_company)
create or replace function join_company(code text, name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  select id into c from companies where invite_code = upper(code);
  if c is null then raise exception '招待コードが正しくありません'; end if;
  insert into members (user_id, company_id, display_name) values (auth.uid(), c, name)
    on conflict (user_id) do update set company_id = excluded.company_id, display_name = excluded.display_name;
  return c;
end $$;

create or replace function create_company(company_name text, admin_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid; o uuid;
begin
  insert into companies (name) values (company_name) returning id into c;
  insert into offices (company_id, name) values (c, '本社') returning id into o;
  insert into members (user_id, company_id, office_id, role, display_name) values (auth.uid(), c, o, 'admin', admin_name);
  return c;
end $$;

-- ---------- Rules on insert ----------

-- A positive test or failed inspection raises an alert; a positive pre-drive test locks the van.
create or replace function on_check_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare vname text; dname text;
begin
  select name into vname from vehicles where id = new.vehicle_id;
  select display_name into dname from members where user_id = new.driver_id;
  if new.alcohol_mg_per_l > 0 then
    insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
    values (new.company_id, 'alcohol', new.vehicle_id, new.driver_id, new.id,
            format('%s %s %s mg/L', vname, dname, to_char(new.alcohol_mg_per_l, 'FM0.00')),
            'アルコール検知。管理者が確認し指示を記録するまで運転不可。');
    if new.kind = 'pre' then
      update vehicles set locked_reason = 'alcohol', locked_at = now() where id = new.vehicle_id;
    end if;
  end if;
  if not new.inspection_ok or not new.feeling_ok then
    insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
    values (new.company_id, 'inspection', new.vehicle_id, new.driver_id, new.id,
            format('%s 点検で要確認', vname), coalesce(new.inspection->>'note', '体調または点検項目に問題あり'));
  end if;
  return new;
end $$;
create trigger check_insert after insert on checks for each row execute function on_check_insert();

-- Manager confirms a check and records the instruction; unlocks the van if they say so.
create or replace function confirm_check(check_id uuid, instruction_text text, unlock boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare ch checks;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into ch from checks where id = check_id and company_id = my_company();
  if ch.id is null then raise exception '見つかりません'; end if;
  update checks set confirmed_by = auth.uid(), confirmed_at = now(), instruction = instruction_text where id = check_id;
  update alerts set resolved_at = now(), resolved_by = auth.uid() where ref_id = check_id and resolved_at is null;
  if unlock then update vehicles set locked_reason = null, locked_at = null where id = ch.vehicle_id; end if;
end $$;

-- Find speeding stretches in one drive: points matched to a road with a known limit (within 20 m,
-- heading-agnostic), at least 10 km/h over for at least 10 s, GPS accuracy under 25 m.
create or replace function detect_speeding(p_drive uuid, margin_kmh int default 10, min_seconds int default 10)
returns int language plpgsql security definer set search_path = public as $$
declare d drives; n int := 0;
begin
  select * into d from drives where id = p_drive;
  delete from speed_events where drive_id = p_drive;
  with matched as (
    select p.t, p.position, p.speed_kmh, r.maxspeed_kmh, r.name
    from drive_points p
    cross join lateral (
      select maxspeed_kmh, name from road_limits rl
      where st_dwithin(rl.geom, p.position, 20)
      order by rl.geom <-> p.position limit 1
    ) r
    where p.drive_id = p_drive and coalesce(p.h_accuracy_m, 0) < 25 and p.speed_kmh is not null
  ), flagged as (
    select *, (speed_kmh >= maxspeed_kmh + margin_kmh) as over from matched
  ), runs as (
    select *, sum(case when over then 0 else 1 end) over (order by t) as grp from flagged
  ), stretches as (
    select min(t) s, max(t) e, max(speed_kmh) top, max(maxspeed_kmh) lim, max(name) road,
           st_makeline(position::geometry order by t)::geography path, count(*) c
    from runs where over group by grp
  )
  insert into speed_events (company_id, drive_id, vehicle_id, driver_id, started_at, ended_at, road_name, limit_kmh, max_speed_kmh, path)
  select d.company_id, d.id, d.vehicle_id, d.driver_id, s, e, road, lim, top, case when c > 1 then path end
  from stretches where extract(epoch from e - s) >= min_seconds;
  get diagnostics n = row_count;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
  select se.company_id, 'speeding', se.vehicle_id, se.driver_id, se.id,
         format('%s %s %s km/h（制限%s）', v.name, coalesce(se.road_name, ''), round(se.max_speed_kmh), se.limit_kmh),
         format('%s から %s 秒超過', to_char(se.started_at at time zone 'Asia/Tokyo', 'HH24:MI'),
                extract(epoch from se.ended_at - se.started_at)::int)
  from speed_events se join vehicles v on v.id = se.vehicle_id where se.drive_id = p_drive;
  return n;
end $$;

-- Detect stops: the van stays within 40 m for 3+ minutes; match to the nearest saved location.
create or replace function detect_stops(p_drive uuid, min_minutes int default 3) returns int
language plpgsql security definer set search_path = public as $$
declare d drives; n int;
begin
  select * into d from drives where id = p_drive;
  delete from stops where drive_id = p_drive;
  with pts as (
    select t, position, coalesce(speed_kmh, 0) v from drive_points where drive_id = p_drive
  ), slow as (
    select *, sum(case when v < 3 then 0 else 1 end) over (order by t) grp, v < 3 as still from pts
  ), clusters as (
    select min(t) a, max(t) l, st_centroid(st_collect(position::geometry))::geography c
    from slow where still group by grp
    having max(t) - min(t) >= make_interval(mins => min_minutes)
  )
  insert into stops (drive_id, company_id, vehicle_id, driver_id, location_id, position, arrived_at, left_at)
  select p_drive, d.company_id, d.vehicle_id, d.driver_id,
         (select id from locations l where l.company_id = d.company_id and st_dwithin(l.position, c, l.radius_m)
          order by l.position <-> c limit 1),
         c, a, l
  from clusters;
  get diagnostics n = row_count;
  return n;
end $$;

-- Called by the phone after uploading a drive's points: draws the route, distance, stops, speeding.
create or replace function finish_drive(p_drive uuid) returns json
language plpgsql security definer set search_path = public as $$
declare d drives; line geography; sp int; st int;
begin
  select * into d from drives where id = p_drive and company_id = my_company();
  if d.id is null then raise exception '見つかりません'; end if;
  select st_makeline(position::geometry order by t)::geography into line from drive_points where drive_id = p_drive;
  update drives set
    route = case when st_npoints(line::geometry) > 1 then st_simplify(line::geometry, 0.00005)::geography end,
    distance_m = coalesce(st_length(line), 0),
    ended_at = coalesce(ended_at, (select max(t) from drive_points where drive_id = p_drive))
  where id = p_drive;
  st := detect_stops(p_drive);
  sp := detect_speeding(p_drive);
  return json_build_object('stops', st, 'speeding', sp);
end $$;

-- Build (or refresh) the day's report from drives, stops and checks. Times in Japan.
create or replace function build_daily_report(p_vehicle uuid, p_day date) returns daily_reports
language plpgsql security definer set search_path = public as $$
declare r daily_reports; drv uuid := auth.uid(); c uuid := my_company();
begin
  insert into daily_reports (company_id, vehicle_id, driver_id, day, out_at, back_at, distance_m, stop_count)
  select c, p_vehicle, drv, p_day, min(started_at), max(ended_at), sum(distance_m),
         (select count(*) from stops s where s.vehicle_id = p_vehicle and s.driver_id = drv
            and (s.arrived_at at time zone 'Asia/Tokyo')::date = p_day)
  from drives where vehicle_id = p_vehicle and driver_id = drv and (started_at at time zone 'Asia/Tokyo')::date = p_day
  on conflict (driver_id, vehicle_id, day) do update set
    out_at = excluded.out_at, back_at = excluded.back_at, distance_m = excluded.distance_m, stop_count = excluded.stop_count
  returning * into r;
  return r;
end $$;

-- Today's board for managers: one row per van.
create or replace view today_board with (security_invoker = true) as
select v.id vehicle_id, v.name vehicle, v.plate, v.ink, v.locked_reason,
       pre.driver_id, m.display_name driver,
       pre.checked_at pre_at, pre.alcohol_mg_per_l pre_alcohol, pre.inspection_ok,
       post.checked_at post_at, post.alcohol_mg_per_l post_alcohol,
       (select coalesce(sum(distance_m),0) from drives d where d.vehicle_id = v.id
          and (d.started_at at time zone 'Asia/Tokyo')::date = (now() at time zone 'Asia/Tokyo')::date) distance_m_today
from vehicles v
left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'pre'
  and (c.checked_at at time zone 'Asia/Tokyo')::date = (now() at time zone 'Asia/Tokyo')::date
  order by checked_at desc limit 1) pre on true
left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'post'
  and (c.checked_at at time zone 'Asia/Tokyo')::date = (now() at time zone 'Asia/Tokyo')::date
  order by checked_at desc limit 1) post on true
left join members m on m.user_id = pre.driver_id;

-- Routes as GeoJSON for the dashboard map
create or replace function routes_geojson(p_day date) returns json
language sql stable security invoker set search_path = public as $$
  select coalesce(json_agg(json_build_object(
    'type','Feature',
    'geometry', st_asgeojson(d.route::geometry)::json,
    'properties', json_build_object('drive_id', d.id, 'vehicle_id', d.vehicle_id, 'vehicle', v.name, 'ink', v.ink,
                                    'driver', m.display_name, 'started_at', d.started_at, 'distance_m', d.distance_m)
  )), '[]'::json)
  from drives d join vehicles v on v.id = d.vehicle_id join members m on m.user_id = d.driver_id
  where d.route is not null and (d.started_at at time zone 'Asia/Tokyo')::date = p_day
$$;

-- ---------- Row-level security ----------

alter table companies enable row level security;
alter table offices enable row level security;
alter table members enable row level security;
alter table vehicles enable row level security;
alter table locations enable row level security;
alter table checks enable row level security;
alter table drives enable row level security;
alter table drive_points enable row level security;
alter table stops enable row level security;
alter table fuel_logs enable row level security;
alter table daily_reports enable row level security;
alter table speed_events enable row level security;
alter table alerts enable row level security;
alter table road_limits enable row level security;

create policy co_read on companies for select using (id = my_company());
create policy co_read on offices for select using (company_id = my_company());
create policy co_write on offices for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());
create policy co_read on members for select using (company_id = my_company());
create policy co_manage on members for update using (company_id = my_company() and is_manager());
create policy co_read on vehicles for select using (company_id = my_company());
create policy co_write on vehicles for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());
create policy co_read on locations for select using (company_id = my_company());
create policy co_write on locations for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());
create policy road_read on road_limits for select using (true);

-- Drivers write their own rows; managers read everything in the company; drivers read their own.
do $$
declare t text;
begin
  foreach t in array array['checks','drives','stops','fuel_logs','daily_reports','speed_events'] loop
    execute format('create policy own_or_manager_read on %I for select using (company_id = my_company() and (driver_id = auth.uid() or is_manager()))', t);
    execute format('create policy own_insert on %I for insert with check (company_id = my_company() and driver_id = auth.uid())', t);
  end loop;
end $$;
create policy own_update on daily_reports for update using (driver_id = auth.uid() and submitted_at is null);
create policy own_update on drives for update using (driver_id = auth.uid());
create policy dispute on speed_events for update using (company_id = my_company() and (driver_id = auth.uid() or is_manager()));

create policy pts_read on drive_points for select using (exists (select 1 from drives d where d.id = drive_id and d.company_id = my_company() and (d.driver_id = auth.uid() or is_manager())));
create policy pts_insert on drive_points for insert with check (exists (select 1 from drives d where d.id = drive_id and d.driver_id = auth.uid()));

create policy alerts_read on alerts for select using (company_id = my_company() and (is_manager() or driver_id = auth.uid()));
create policy alerts_resolve on alerts for update using (company_id = my_company() and is_manager());

-- Records must be kept at least one year: no deletes on checks for anyone through the API.
revoke delete on checks from anon, authenticated;
