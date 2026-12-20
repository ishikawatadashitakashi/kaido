-- Kaidō Fleet 0012: service work. Customer sites, their equipment, jobs with appointment windows
-- and deadlines, automatic arrival/finish from GPS stops, nearest-van dispatch for emergencies,
-- visit history per site, and service numbers (on time, first-time fix, response time).
-- Safe to run more than once.

-- ---------- Customer sites ----------
alter table locations add column if not exists kind text;            -- 飲食店 / ホテル / 病院 ...
alter table locations add column if not exists customer text;        -- the customer (chain) name
alter table locations add column if not exists address text;
alter table locations add column if not exists phone text;
alter table locations add column if not exists access_note text;     -- 搬入口, parking, best hours
alter table locations add column if not exists open_hours text;

create table if not exists equipment (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  location_id uuid not null references locations on delete cascade,
  kind text not null,                 -- 製氷機, 業務用冷凍冷蔵庫 ...
  model text,
  serial text,
  installed_on date,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists equipment_loc on equipment (location_id);
alter table equipment enable row level security;
drop policy if exists co_read on equipment;
create policy co_read on equipment for select using (company_id = my_company());
drop policy if exists co_write on equipment;
create policy co_write on equipment for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());

-- ---------- Jobs ----------
create table if not exists jobs (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  location_id uuid not null references locations on delete cascade,
  equipment_id uuid references equipment on delete set null,
  kind text not null check (kind in ('inspection', 'repair', 'delivery', 'install', 'cleaning', 'emergency')),
  priority text not null default 'scheduled' check (priority in ('emergency', 'same_day', 'next_day', 'scheduled')),
  title text not null,
  window_start timestamptz,
  window_end timestamptz,
  due_at timestamptz,                 -- the promise to the customer
  vehicle_id uuid references vehicles on delete set null,
  driver_id uuid references members (user_id) on delete set null,
  assigned_at timestamptz,
  status text not null default 'open' check (status in ('open', 'assigned', 'on_site', 'done', 'parts', 'cancelled')),
  arrived_at timestamptz,
  finished_at timestamptz,
  stop_id uuid references stops on delete set null,
  result_note text,
  parts text,
  signed_by text,
  follow_of uuid references jobs on delete set null,
  created_at timestamptz not null default now(),
  created_by uuid
);
create index if not exists jobs_co_win on jobs (company_id, window_start);
create index if not exists jobs_loc on jobs (location_id, window_start desc);
create index if not exists jobs_van on jobs (vehicle_id, window_start);
alter table jobs enable row level security;
drop policy if exists co_read on jobs;
create policy co_read on jobs for select using (company_id = my_company());

-- How long a kind of job usually takes on site (minutes), for "free at" estimates.
create or replace function job_minutes(k text) returns int language sql immutable as $$
  select case k when 'inspection' then 50 when 'repair' then 75 when 'delivery' then 12 when 'install' then 130
                when 'cleaning' then 65 when 'emergency' then 70 else 60 end $$;

create or replace function job_kind_ja(k text) returns text language sql immutable as $$
  select case k when 'inspection' then '定期点検' when 'repair' then '修理' when 'delivery' then '部品納品' when 'install' then '設置'
                when 'cleaning' then '洗浄' when 'emergency' then '緊急修理' else k end $$;

-- The day a job belongs to, in Tokyo.
create or replace function job_day(j jobs) returns date language sql immutable as $$
  select (coalesce(j.window_start, j.arrived_at, j.created_at) at time zone 'Asia/Tokyo')::date $$;

-- ---------- Arrival and finish from GPS stops ----------
-- A stop at a job's site by the assigned van marks the job as arrived; leaving marks it finished.
create or replace function on_stop_job() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare j jobs;
begin
  if current_setting('fleet.seeding', true) = 'on' then return new; end if;
  select * into j from jobs
  where company_id = new.company_id and vehicle_id = new.vehicle_id and status in ('assigned', 'on_site')
    and (stop_id = new.id or (stop_id is null and
         (location_id = new.location_id or exists (select 1 from locations l where l.id = jobs.location_id
                                                    and st_dwithin(l.position, new.position, greatest(l.radius_m, 80))))))
    and coalesce(window_start, created_at) < new.arrived_at + interval '6 hours'
  order by (stop_id = new.id) desc nulls last, coalesce(window_start, created_at) limit 1;
  if j.id is null then return new; end if;
  update jobs set stop_id = new.id, arrived_at = coalesce(arrived_at, new.arrived_at),
                  status = case when new.left_at is not null and status = 'on_site' then 'done'
                                when status = 'assigned' then 'on_site' else status end,
                  finished_at = case when new.left_at is not null then new.left_at else finished_at end
  where id = j.id;
  return new;
end $$;
drop trigger if exists stop_job on stops;
create trigger stop_job after insert or update of left_at on stops for each row execute function on_stop_job();

-- ---------- Manager: day view ----------
create or replace function day_jobs(p_day date, p_at timestamptz default now())
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select coalesce(jsonb_agg(x order by x->>'start'), '[]') from (
    select jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at, 'created_at', j.created_at,
      'assigned_at', j.assigned_at, 'arrived_at', j.arrived_at, 'finished_at', j.finished_at,
      'start', coalesce(j.arrived_at, j.window_start, j.created_at),
      'est_min', job_minutes(j.kind), 'result_note', j.result_note, 'parts', j.parts,
      'vehicle_id', j.vehicle_id, 'vehicle', v.name, 'ink', v.ink, 'driver', m.display_name,
      'location_id', l.id, 'site', l.name, 'site_kind', l.kind, 'customer', l.customer, 'address', l.address, 'access_note', l.access_note,
      'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry),
      'equipment', e.kind, 'model', e.model,
      -- how the promise is going
      'sla', case
        when j.status = 'cancelled' then 'cancelled'
        when j.arrived_at is not null and j.arrived_at <= coalesce(j.window_end, j.due_at, j.arrived_at) then 'ok'
        when j.arrived_at is not null then 'late'
        when coalesce(j.window_end, j.due_at) < p_at then 'breach'
        when j.priority in ('emergency', 'same_day') and j.due_at is not null and j.created_at < p_at and
             extract(epoch from p_at - j.created_at) > 0.75 * extract(epoch from j.due_at - j.created_at) then 'risk'
        when j.window_end is not null and j.window_end < p_at + interval '45 minutes' then 'risk'
        else 'ok' end) x
    from jobs j
    join locations l on l.id = j.location_id
    left join vehicles v on v.id = j.vehicle_id
    left join members m on m.user_id = j.driver_id
    left join equipment e on e.id = j.equipment_id
    where j.company_id = my_company() and job_day(j) = p_day
      and (j.created_at <= p_at or j.window_start <= p_at + interval '2 days')
  ) q $$;

-- ---------- Manager: who can get there first ----------
-- Ranks today's working vans for a job: where each van is now, when it frees up, drive time, what is left.
create or replace function nearby_vans(p_job uuid, p_at timestamptz default now())
returns jsonb language plpgsql stable security invoker set search_path = public, extensions as $$
declare j jobs; site geography; out jsonb;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '見つかりません'; end if;
  select position into site from locations where id = j.location_id;
  with vans as (
    select v.id, v.name, v.ink,
           (select c.driver_id from checks c where c.vehicle_id = v.id and c.kind = 'pre' and c.checked_at <= p_at
              and (c.checked_at at time zone 'Asia/Tokyo')::date = (p_at at time zone 'Asia/Tokyo')::date order by c.checked_at desc limit 1) drv,
           exists (select 1 from checks c where c.vehicle_id = v.id and c.kind = 'post' and c.checked_at <= p_at
              and (c.checked_at at time zone 'Asia/Tokyo')::date = (p_at at time zone 'Asia/Tokyo')::date) back
    from vehicles v where v.company_id = my_company() and v.locked_reason is null
  ), pos as (
    select vans.*, (select p.position from drive_points p join drives d on d.id = p.drive_id
                     where d.vehicle_id = vans.id and p.t <= p_at and p.t > p_at - interval '10 hours' order by p.t desc limit 1) here,
           (select o.depot from offices o where o.company_id = my_company() order by created_at limit 1) depot
    from vans where drv is not null and not back
  ), st as (
    select pos.*, coalesce(here, depot) at_pos,
      (select jsonb_build_object('site', l.name, 'kind', jj.kind, 'arrived', jj.arrived_at,
               'free_at', greatest(p_at, jj.arrived_at + make_interval(mins => job_minutes(jj.kind))))
         from jobs jj join locations l on l.id = jj.location_id
        where jj.vehicle_id = pos.id and jj.status = 'on_site' and jj.arrived_at <= p_at order by jj.arrived_at desc limit 1) busy,
      (select count(*) from jobs jj where jj.vehicle_id = pos.id and jj.status in ('assigned') and jj.id <> p_job
          and job_day(jj) = (p_at at time zone 'Asia/Tokyo')::date) left_today,
      (select min(jj.window_start) from jobs jj where jj.vehicle_id = pos.id and jj.status = 'assigned' and jj.id <> p_job
          and jj.window_start > p_at and job_day(jj) = (p_at at time zone 'Asia/Tokyo')::date) next_at,
      (select count(*) from equipment e join jobs jj on jj.equipment_id = e.id
        where jj.vehicle_id = pos.id and e.kind = (select kind from equipment where id = j.equipment_id)
          and jj.status in ('done') and jj.finished_at > p_at - interval '90 days') same_kind
    from pos
  ), ranked as (
    select st.*, round((st_distance(at_pos, site) / 1000.0)::numeric, 1) km,
           -- city driving: ~1.35 x straight line at ~18 km/h, at least 4 minutes
           greatest(4, round((st_distance(at_pos, site) * 1.35 / 1000.0 / 18 * 60)::numeric)) drive_min,
           greatest(0, round((extract(epoch from (coalesce((busy->>'free_at')::timestamptz, p_at) - p_at)) / 60)::numeric)) wait_min
    from st
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vehicle_id', id, 'vehicle', name, 'ink', ink, 'driver', (select display_name from members where user_id = drv),
           'lon', st_x(at_pos::geometry), 'lat', st_y(at_pos::geometry), 'km', km,
           'drive_min', drive_min, 'wait_min', wait_min, 'eta_min', drive_min + wait_min,
           'eta', p_at + make_interval(mins => (drive_min + wait_min)::int),
           'state', case when busy is not null then '作業中' when here is null then '営業所' else '移動中' end,
           'busy_site', busy->>'site', 'free_at', busy->>'free_at', 'left_today', left_today, 'next_at', next_at,
           'same_kind', same_kind) order by drive_min + wait_min, left_today), '[]')
  into out from ranked;
  return out;
end $$;

-- ---------- Manager: create and assign ----------
create or replace function create_job(p_location uuid, p_kind text, p_title text, p_priority text default 'scheduled',
                                      p_window_start timestamptz default null, p_window_end timestamptz default null,
                                      p_equipment uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); id uuid; due timestamptz; today date := (now() at time zone 'Asia/Tokyo')::date;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if not exists (select 1 from locations where locations.id = p_location and company_id = co) then raise exception '現場が見つかりません'; end if;
  due := case p_priority
    when 'emergency' then now() + interval '4 hours'
    when 'same_day' then (today::timestamp + interval '19 hours') at time zone 'Asia/Tokyo'
    when 'next_day' then ((today + 1)::timestamp + interval '17 hours') at time zone 'Asia/Tokyo'
    else p_window_end end;
  insert into jobs (company_id, location_id, equipment_id, kind, priority, title, window_start, window_end, due_at, created_by)
  values (co, p_location, p_equipment, p_kind, coalesce(p_priority, 'scheduled'), p_title,
          coalesce(p_window_start, case when p_priority = 'emergency' then now() end), coalesce(p_window_end, due), due, auth.uid())
  returning jobs.id into id;
  return id;
end $$;

create or replace function assign_job(p_job uuid, p_vehicle uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); drv uuid; v vehicles;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into v from vehicles where id = p_vehicle and company_id = co;
  if v.id is null then raise exception '車両が見つかりません'; end if;
  if v.locked_reason is not null then raise exception '運転できない車両です'; end if;
  select c.driver_id into drv from checks c where c.vehicle_id = v.id and c.kind = 'pre'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = (now() at time zone 'Asia/Tokyo')::date order by c.checked_at desc limit 1;
  update jobs set vehicle_id = v.id, driver_id = drv, assigned_at = now(), status = 'assigned'
  where id = p_job and company_id = co and status in ('open', 'assigned');
  if not found then raise exception 'この作業は割り当てできません'; end if;
  return jsonb_build_object('vehicle', v.name, 'driver', (select display_name from members where user_id = drv));
end $$;

create or replace function cancel_job(p_job uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  update jobs set status = 'cancelled' where id = p_job and company_id = my_company() and status in ('open', 'assigned');
end $$;

-- ---------- Driver: today's jobs and the visit report ----------
create or replace function my_jobs(p_day date default (now() at time zone 'Asia/Tokyo')::date)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at,
      'arrived_at', j.arrived_at, 'finished_at', j.finished_at, 'result_note', j.result_note, 'parts', j.parts, 'signed_by', j.signed_by,
      'site', l.name, 'address', l.address, 'phone', l.phone, 'access_note', l.access_note, 'open_hours', l.open_hours,
      'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry),
      'equipment', e.kind, 'model', e.model, 'serial', e.serial,
      'last_visit', (select jsonb_build_object('at', p.finished_at, 'title', p.title, 'note', p.result_note)
                       from jobs p where p.location_id = j.location_id and p.id <> j.id and p.finished_at < coalesce(j.window_start, now())
                       order by p.finished_at desc limit 1))
    order by j.priority = 'emergency' desc, coalesce(j.arrived_at, j.window_start, j.created_at)), '[]')
  from jobs j join locations l on l.id = j.location_id left join equipment e on e.id = j.equipment_id
  join members me on me.user_id = auth.uid() and me.company_id = j.company_id
  where (j.driver_id = auth.uid() or j.vehicle_id in (select c.vehicle_id from checks c where c.driver_id = auth.uid() and c.kind = 'pre'
            and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day))
    and job_day(j) = p_day and j.status <> 'cancelled' $$;

-- The technician's report: result, parts, who signed. Arrival and finish come from GPS but can be set by hand.
create or replace function report_job(p_job uuid, p_status text, p_note text default null, p_parts text default null,
                                      p_signed_by text default null, p_arrived timestamptz default null, p_finished timestamptz default null)
returns void language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '見つかりません'; end if;
  if j.driver_id is distinct from auth.uid() and not is_manager()
     and not exists (select 1 from checks c where c.driver_id = auth.uid() and c.vehicle_id = j.vehicle_id and c.kind = 'pre'
                     and (c.checked_at at time zone 'Asia/Tokyo')::date = job_day(j)) then
    raise exception '担当の作業ではありません';
  end if;
  if p_status not in ('on_site', 'done', 'parts') then raise exception '状態が正しくありません'; end if;
  update jobs set status = p_status, result_note = coalesce(p_note, result_note), parts = coalesce(p_parts, parts),
                  signed_by = coalesce(p_signed_by, signed_by), driver_id = coalesce(driver_id, auth.uid()),
                  arrived_at = coalesce(p_arrived, arrived_at, now()),
                  finished_at = case when p_status in ('done', 'parts') then coalesce(p_finished, finished_at, now()) else finished_at end
  where id = p_job;
  if j.kind = 'install' and p_status = 'done' and j.equipment_id is not null then
    update equipment set installed_on = (now() at time zone 'Asia/Tokyo')::date where id = j.equipment_id;
  end if;
end $$;

-- ---------- Site card: equipment and every visit ----------
create or replace function site_detail(p_location uuid)
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', l.id, 'name', l.name, 'kind', l.kind, 'customer', l.customer, 'address', l.address, 'phone', l.phone,
    'access_note', l.access_note, 'open_hours', l.open_hours, 'code', l.external_id,
    'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry),
    'equipment', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'model', e.model, 'serial', e.serial,
                     'installed_on', e.installed_on,
                     'last', (select max(finished_at) from jobs x where x.equipment_id = e.id and x.status in ('done', 'parts')),
                     'repairs_90d', (select count(*) from jobs x where x.equipment_id = e.id and x.kind in ('repair', 'emergency')
                                      and x.created_at > now() - interval '90 days')) order by e.kind), '[]')
                  from equipment e where e.location_id = l.id),
    'visits', (select coalesce(jsonb_agg(v order by v->>'at' desc), '[]') from (
                 select jsonb_build_object('id', j.id, 'at', coalesce(j.arrived_at, j.window_start), 'finished_at', j.finished_at,
                   'kind_ja', job_kind_ja(j.kind), 'title', j.title, 'status', j.status, 'note', j.result_note, 'parts', j.parts,
                   'vehicle', v.name, 'ink', v.ink, 'driver', m.display_name, 'equipment', e.kind,
                   'on_time', j.arrived_at <= coalesce(j.window_end, j.due_at, j.arrived_at),
                   'minutes', round(extract(epoch from j.finished_at - j.arrived_at) / 60)) v
                 from jobs j left join vehicles v on v.id = j.vehicle_id left join members m on m.user_id = j.driver_id
                 left join equipment e on e.id = j.equipment_id
                 where j.location_id = l.id and j.status <> 'cancelled' order by coalesce(j.arrived_at, j.window_start) desc limit 40) q))
  from locations l where l.id = p_location and l.company_id = my_company() $$;

create or replace function site_list()
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'kind', l.kind, 'customer', l.customer, 'address', l.address,
           'visits', (select count(*) from jobs j where j.location_id = l.id and j.status in ('done', 'parts')),
           'last', (select max(finished_at) from jobs j where j.location_id = l.id),
           'next', (select min(window_start) from jobs j where j.location_id = l.id and j.status in ('open', 'assigned') and j.window_start > now()),
           'repairs_90d', (select count(*) from jobs j where j.location_id = l.id and j.kind in ('repair', 'emergency') and j.created_at > now() - interval '90 days'))
         order by l.name), '[]')
  from locations l where l.company_id = my_company() and l.kind is not null $$;

-- ---------- Service numbers ----------
create or replace function service_stats(p_from date, p_to date)
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  with j as (
    select j.*, v.name van, v.ink from jobs j left join vehicles v on v.id = j.vehicle_id
    where j.company_id = my_company() and job_day(j) between p_from and p_to and j.status in ('done', 'parts')
  ), em as (
    select extract(epoch from arrived_at - created_at) / 60 m from j where kind = 'emergency' and arrived_at is not null
  ), d as (
    -- time moving = time out minus time parked
    select dr.vehicle_id, sum(extract(epoch from coalesce(dr.ended_at, dr.started_at) - dr.started_at))
             - coalesce((select sum(extract(epoch from s.left_at - s.arrived_at)) from stops s where s.vehicle_id = dr.vehicle_id and s.left_at is not null
                          and (s.arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to), 0) drive_s
    from drives dr where dr.company_id = my_company() and (dr.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    group by dr.vehicle_id
  )
  select jsonb_build_object(
    'jobs', (select count(*) from j),
    'on_time_pct', (select round(100.0 * count(*) filter (where arrived_at <= coalesce(window_end, due_at, arrived_at)) / nullif(count(*), 0)) from j),
    'ftf_pct', (select round(100.0 * count(*) filter (where status = 'done') / nullif(count(*), 0)) from j where kind in ('repair', 'emergency') and follow_of is null),
    'emergencies', (select count(*) from em),
    'em_median_min', (select round(percentile_cont(0.5) within group (order by m)) from em),
    'em_within_2h_pct', (select round(100.0 * count(*) filter (where m <= 120) / nullif(count(*), 0)) from em),
    'avg_site_min', (select round(avg(extract(epoch from finished_at - arrived_at) / 60)) from j),
    'by_kind', (select jsonb_object_agg(k, n) from (select job_kind_ja(kind) k, count(*) n from j group by kind) q),
    'by_van', (select coalesce(jsonb_agg(x order by x->>'van'), '[]') from (
        select jsonb_build_object('van', j.van, 'ink', j.ink, 'jobs', count(*),
          'site_h', round(sum(extract(epoch from finished_at - arrived_at)) / 3600.0, 1),
          'drive_h', round(max(d.drive_s) / 3600.0, 1),
          'on_time_pct', round(100.0 * count(*) filter (where arrived_at <= coalesce(window_end, due_at, arrived_at)) / count(*))) x
        from j left join d on d.vehicle_id = j.vehicle_id where j.vehicle_id is not null group by j.vehicle_id, j.van, j.ink) q),
    'repeat_sites', (select coalesce(jsonb_agg(x), '[]') from (
        select jsonb_build_object('location_id', l.id, 'site', l.name, 'repairs', count(*)) x
        from j join locations l on l.id = j.location_id where j.kind in ('repair', 'emergency')
        group by l.id, l.name having count(*) >= 2 order by count(*) desc limit 6) q)
  ) $$;

revoke execute on function day_jobs(date, timestamptz), nearby_vans(uuid, timestamptz), create_job(uuid, text, text, text, timestamptz, timestamptz, uuid),
  assign_job(uuid, uuid), cancel_job(uuid), my_jobs(date), report_job(uuid, text, text, text, text, timestamptz, timestamptz),
  site_detail(uuid), site_list(), service_stats(date, date) from public, anon;
grant execute on function day_jobs(date, timestamptz), nearby_vans(uuid, timestamptz), create_job(uuid, text, text, text, timestamptz, timestamptz, uuid),
  assign_job(uuid, uuid), cancel_job(uuid), my_jobs(date), report_job(uuid, text, text, text, text, timestamptz, timestamptz),
  site_detail(uuid), site_list(), service_stats(date, date) to authenticated;
revoke execute on function on_stop_job() from public, anon, authenticated;

-- ---------- Sample: service-team month ----------
-- Sites, equipment and jobs for the sample made by tools/seedgen/gen_service.py.
create or replace function fleet_demo3_sites(p jsonb, ids jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); x jsonb; i int; lid uuid; eq jsonb; n int := 0;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  for x, i in select e, o - 1 from jsonb_array_elements(p->'sites') with ordinality t(e, o) loop
    lid := (ids->'locs'->>i)::uuid;
    update locations set kind = x->>'kind', customer = x->>'cust', address = x->>'addr', phone = x->>'tel',
                         access_note = nullif(x->>'acc', ''), open_hours = x->>'hours', external_id = x->>'code', radius_m = 80
    where id = lid and company_id = co;
    for eq in select e from jsonb_array_elements(x->'eq') t(e) loop
      insert into equipment (company_id, location_id, kind, model, serial, installed_on)
      values (co, lid, eq->>'k', eq->>'m', eq->>'sn', make_date((eq->>'y')::int, (eq->>'mo')::int, 1));
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;

create or replace function fleet_demo3_jobs(p jsonb, ids jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare
  co uuid := my_company(); mgr uuid := auth.uid(); d int := (p->>'d')::int; day0 date := (now() at time zone 'Asia/Tokyo')::date;
  base timestamptz := ((day0 - (p->>'d')::int)::timestamp) at time zone 'Asia/Tokyo';
  r jsonb; j jsonb; van uuid; drv uuid; lid uuid; eid uuid; made int := 0; arr timestamptz; fin timestamptz; ws timestamptz; we timestamptz;
  cr timestamptz; st text; sid uuid; prev uuid; k text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  for r in select x from jsonb_array_elements(p->'runs') t(x) loop
    van := (ids->'vans'->>((r->>'v')::int))::uuid; drv := (ids->'drivers'->>((r->>'v')::int))::uuid;
    for j in select x from jsonb_array_elements(r->'jobs') t(x) loop
      lid := (ids->'locs'->>((j->>'s')::int))::uuid;
      select id into eid from equipment where location_id = lid and serial = j->>'sn' limit 1;
      arr := base + make_interval(secs => (j->>'a')::int); fin := base + make_interval(secs => (j->>'f')::int);
      k := j->>'k';
      if k = 'emergency' then
        cr := base + make_interval(secs => (j->>'c')::int); ws := cr; we := cr + interval '4 hours';
      else
        ws := base + make_interval(hours => (j->'w'->>0)::int); we := base + make_interval(hours => (j->'w'->>1)::int);
        cr := base - make_interval(days => 2 + (made % 9)) + interval '10 hours';
      end if;
      st := case when fin <= now() then (j->>'r') when arr <= now() then 'on_site' else 'assigned' end;
      select s.id into sid from stops s where s.vehicle_id = van and s.location_id = lid and s.arrived_at = arr limit 1;
      prev := null;
      if (j->>'fu') is not null then
        select id into prev from jobs where location_id = lid and status = 'parts' and finished_at < arr order by finished_at desc limit 1;
      end if;
      insert into jobs (company_id, location_id, equipment_id, kind, priority, title, window_start, window_end, due_at,
                        vehicle_id, driver_id, assigned_at, status, arrived_at, finished_at, stop_id, result_note, parts, signed_by,
                        follow_of, created_at, created_by)
      values (co, lid, eid, case when k = 'emergency' then 'emergency' else k end,
              case when k = 'emergency' then 'emergency' when k = 'repair' and prev is null then 'next_day' else 'scheduled' end,
              j->>'n', ws, we, we, van, drv,
              case when k = 'emergency' then cr + interval '3 minutes' else cr end,
              st, case when st <> 'assigned' then arr end, case when st in ('done', 'parts') then fin end,
              case when st <> 'assigned' then sid end,
              case when st = 'parts' then '部品取り寄せ（' || (j->>'part') || '）。仮対応済み。'
                   when st = 'done' and k in ('repair', 'emergency') then '対応完了。動作確認済み。'
                   when st = 'done' and k = 'inspection' then '異常なし。フィルター清掃。'
                   when st = 'done' then '完了' end,
              case when st = 'parts' then j->>'part' when (j->>'fu') is not null and st = 'done' then substring(j->>'n' from '（(.*)）') end,
              case when st in ('done', 'parts') then (array['店長','料理長','施設長','担当者','副店長'])[1 + (made % 5)] end,
              prev, cr, mgr);
      -- a finished installation means a new machine at the site
      if k = 'install' and st = 'done' and eid is not null then
        update equipment set installed_on = (arr at time zone 'Asia/Tokyo')::date where id = eid;
      end if;
      made := made + 1;
    end loop;
  end loop;
  return made;
end $$;

-- The sample loader's note for each day comes from the generator when it has one.
revoke execute on function fleet_demo3_sites(jsonb, jsonb), fleet_demo3_jobs(jsonb, jsonb) from public, anon;
grant execute on function fleet_demo3_sites(jsonb, jsonb), fleet_demo3_jobs(jsonb, jsonb) to authenticated;
