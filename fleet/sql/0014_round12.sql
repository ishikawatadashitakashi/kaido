-- Round 12: arrivals that survive Tokyo parking.
-- Technicians park in coin parking 100-300 m away or underground with no GPS.
-- Sites default to a 250 m arrival radius, a GPS gap that starts near the site counts as arrival,
-- and a technician can mark 到着 by hand (recorded as manual, so the office can tell them apart).

alter table jobs add column if not exists arrived_how text check (arrived_how in ('gps', 'gps_gap', 'manual'));

create or replace function jobs_arrived_how() returns trigger language plpgsql as $$
begin
  if new.status = 'on_site' and old.status is distinct from 'on_site' and new.arrived_how is null then
    new.arrived_how := 'manual';
  end if;
  return new;
end $$;
drop trigger if exists jobs_arrived_how on jobs;
create trigger jobs_arrived_how before update on jobs for each row execute function jobs_arrived_how();

create or replace function live_visits(p_drive uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d drives; j record; last_pt record; still_from timestamptz; left_pt timestamptz; gap_at timestamptz; changed int := 0;
begin
  select * into d from drives where id = p_drive and company_id = my_company();
  if d.id is null then raise exception '見つかりません'; end if;
  if d.driver_id <> auth.uid() and not is_manager() then raise exception '自分の運転だけ更新できます'; end if;
  select t, position, coalesce(speed_kmh, 0) v into last_pt from drive_points where drive_id = p_drive order by t desc limit 1;
  if last_pt.t is null then return jsonb_build_object('changed', 0); end if;

  for j in
    select jb.id, jb.status, l.position site, greatest(l.radius_m, 250) r
    from jobs jb join locations l on l.id = jb.location_id
    where jb.company_id = d.company_id and jb.vehicle_id = d.vehicle_id and jb.status in ('assigned', 'on_site')
      and (coalesce(jb.window_start, jb.due_at, jb.created_at) at time zone 'Asia/Tokyo')::date
          = (last_pt.t at time zone 'Asia/Tokyo')::date
  loop
    if j.status = 'assigned' then
      -- the latest run of slow points near the site
      select min(t) into still_from from (
        select t, sum(case when coalesce(speed_kmh, 0) < 3 and st_dwithin(position, j.site, j.r) then 0 else 1 end)
                 over (order by t desc) brk
        from drive_points where drive_id = p_drive and t > last_pt.t - interval '2 hours'
      ) x where brk = 0;
      -- underground or indoor parking: the GPS goes quiet for 5+ minutes right next to the site
      select p.t into gap_at from (
        select t, position, coalesce(speed_kmh, 0) v, lead(t) over (order by t) nt
        from drive_points where drive_id = p_drive and t > last_pt.t - interval '4 hours'
      ) p where p.v < 15 and st_dwithin(p.position, j.site, j.r) and p.nt - p.t >= interval '5 minutes'
      order by p.t limit 1;
      if still_from is not null and last_pt.t - still_from >= interval '3 minutes' then
        update jobs set status = 'on_site', arrived_at = coalesce(arrived_at, still_from), arrived_how = 'gps' where id = j.id and status = 'assigned';
        changed := changed + 1;
      elsif gap_at is not null then
        update jobs set status = 'on_site', arrived_at = coalesce(arrived_at, gap_at), arrived_how = 'gps_gap' where id = j.id and status = 'assigned';
        changed := changed + 1;
      end if;
    elsif j.status = 'on_site' and not st_dwithin(last_pt.position, j.site, j.r + 150) and last_pt.v >= 5 then
      select max(t) into left_pt from drive_points where drive_id = p_drive and st_dwithin(position, j.site, j.r)
        and t <= last_pt.t;
      update jobs set status = 'done', finished_at = coalesce(finished_at, left_pt, last_pt.t) where id = j.id and status = 'on_site';
      changed := changed + 1;
    end if;
  end loop;
  return jsonb_build_object('changed', changed);
end $$;
revoke all on function live_visits(uuid) from public, anon;
grant execute on function live_visits(uuid) to authenticated;

create or replace function my_jobs(p_day date default (now() at time zone 'Asia/Tokyo')::date)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at,
      'arrived_at', j.arrived_at, 'arrived_how', j.arrived_how, 'finished_at', j.finished_at, 'result_note', j.result_note, 'parts', j.parts, 'signed_by', j.signed_by,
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

create or replace function day_jobs(p_day date, p_at timestamptz default now())
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select coalesce(jsonb_agg(x order by x->>'start'), '[]') from (
    select jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at, 'created_at', j.created_at,
      'assigned_at', j.assigned_at, 'arrived_at', j.arrived_at, 'arrived_how', j.arrived_how, 'finished_at', j.finished_at,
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

-- Everything the app's day map draws for one van and one day, in one call:
-- the route with times (for direction and replay), customer visits in order, speeding spots,
-- other stops of 5+ minutes away from customers and the depot, and the depot itself.
create or replace function day_map(p_vehicle uuid, p_day date default (now() at time zone 'Asia/Tokyo')::date)
returns jsonb language plpgsql stable security definer set search_path = public, extensions as $$
declare v vehicles; dep geography; t0 timestamptz := (p_day::timestamp at time zone 'Asia/Tokyo'); t1 timestamptz;
begin
  t1 := t0 + interval '1 day';
  select * into v from vehicles where id = p_vehicle and company_id = my_company();
  if v.id is null then raise exception '見つかりません'; end if;
  if not is_manager() and not exists (select 1 from drives where vehicle_id = v.id and driver_id = auth.uid() and started_at >= t0 - interval '1 day' and started_at < t1)
     and not exists (select 1 from checks where vehicle_id = v.id and driver_id = auth.uid() and checked_at >= t0 and checked_at < t1) then
    raise exception 'この車両の記録は見られません';
  end if;
  select o.depot into dep from offices o where o.id = v.office_id;
  if dep is null then select o.depot into dep from offices o where o.company_id = v.company_id and o.depot is not null limit 1; end if;

  return jsonb_build_object(
    'depot', case when dep is null then null else jsonb_build_array(st_x(dep::geometry), st_y(dep::geometry)) end,
    'drives', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'start', d.started_at, 'end', d.ended_at, 'pts', (
          -- about one point every 15 s is plenty for drawing and replay
          select coalesce(jsonb_agg(jsonb_build_array(round(st_x(p.position::geometry)::numeric, 6), round(st_y(p.position::geometry)::numeric, 6),
                                                      extract(epoch from p.t)::bigint) order by p.t), '[]')
          from (select position, t, row_number() over (order by t) rn,
                       count(*) over () n from drive_points where drive_id = d.id) p
          where p.rn = 1 or p.rn = p.n or p.rn % greatest(1, p.n / 900) = 0)) order by d.started_at)
      from drives d where d.vehicle_id = v.id and d.started_at >= t0 and d.started_at < t1), '[]'),
    'visits', coalesce((
      select jsonb_agg(jsonb_build_object('id', j.id, 'site', l.name, 'kind_ja', job_kind_ja(j.kind), 'title', j.title,
          'status', j.status, 'emergency', j.priority = 'emergency', 'arrived_at', j.arrived_at, 'finished_at', j.finished_at,
          'window_start', j.window_start, 'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry))
        order by coalesce(j.arrived_at, j.window_start, j.due_at, j.created_at))
      from jobs j join locations l on l.id = j.location_id
      where j.vehicle_id = v.id and j.status <> 'cancelled'
        and (coalesce(j.arrived_at, j.window_start, j.due_at, j.created_at) at time zone 'Asia/Tokyo')::date = p_day), '[]'),
    'speeding', coalesce((
      select jsonb_agg(jsonb_build_object('lon', st_x(c::geometry), 'lat', st_y(c::geometry), 'at', s.started_at,
          'limit', s.limit_kmh, 'max', round(s.max_speed_kmh), 'road', s.road_name) order by s.started_at)
      from speed_events s
      cross join lateral (select coalesce(st_lineinterpolatepoint(s.path::geometry, 0.5)::geography,
                                          (select position from drive_points where drive_id = s.drive_id and t >= s.started_at order by t limit 1)) c) x
      where s.vehicle_id = v.id and s.started_at >= t0 and s.started_at < t1 and c is not null), '[]'),
    'stops', coalesce((
      select jsonb_agg(jsonb_build_object('lon', st_x(st.position::geometry), 'lat', st_y(st.position::geometry),
          'from', st.arrived_at, 'to', st.left_at, 'min', round(extract(epoch from st.left_at - st.arrived_at) / 60)) order by st.arrived_at)
      from stops st
      where st.vehicle_id = v.id and st.arrived_at >= t0 and st.arrived_at < t1 and st.left_at is not null
        and st.left_at - st.arrived_at >= interval '5 minutes'
        and (dep is null or not st_dwithin(st.position, dep, 200))
        and not exists (select 1 from jobs j join locations l on l.id = j.location_id
                        where j.vehicle_id = v.id and st_dwithin(l.position, st.position, greatest(l.radius_m, 250))
                          and coalesce(j.arrived_at, j.window_start) between st.arrived_at - interval '1 hour' and coalesce(st.left_at, t1))), '[]')
  );
end $$;
revoke all on function day_map(uuid, date) from public, anon;
grant execute on function day_map(uuid, date) to authenticated;
