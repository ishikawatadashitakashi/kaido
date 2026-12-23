-- 0038: give a van to a visit on a coming day, and see at a glance which days still have visits without one.
-- 近い車両 works from where the vans are now, so it only made sense today; a visit next week could not be assigned at all.

-- How many of a van's visits that day would be reached too late: one after another with the drive between them,
-- each reached inside its promised window (the window is a promise to arrive, as everywhere else). Tried by deadline and by start; the better order counts.
-- p_with adds the visit p_job to the van's own; without it, it is left out.
create or replace function van_late(p_vehicle uuid, p_driver uuid, p_day date, p_job uuid, p_with boolean) returns int
language plpgsql stable security definer set search_path = public, extensions as $$
declare x record; cur timestamptz; here geography; a timestamptz; n int; best int;
begin
  for o in 1..2 loop
    cur := null; here := null; n := 0;
    for x in select q.* from (
        select j.window_start as s, coalesce(j.window_end, j.window_start + interval '1 hour') as last,
               make_interval(mins => job_minutes(j.kind)) as m, l.position as p, j.id
          from jobs j join locations l on l.id = j.location_id join vehicles v on v.id = p_vehicle and v.company_id = j.company_id
         where case when j.id = p_job then p_with else (j.vehicle_id = p_vehicle or j.driver_id = p_driver) and j.status in ('assigned', 'on_site') end
           and j.window_start is not null
           and coalesce(j.window_start, j.arrived_at, j.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
           and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo') q
       order by case when o = 1 then q.last else q.s end, q.last, q.id loop
      a := greatest(x.s, cur + make_interval(mins => go_min(here, x.p)));
      if a > x.last then n := n + 1; continue; end if;
      cur := a + x.m; here := x.p;
    end loop;
    best := least(best, n); exit when best = 0;
  end loop;
  return best;
end $$;
revoke all on function van_late(uuid, uuid, date, uuid, boolean) from public, anon, authenticated;

-- Is there no 40-minute break between 11:00 and 14:30? Only a note for the office: nothing is refused for it.
create or replace function van_no_lunch(p_vehicle uuid, p_driver uuid, p_day date) returns boolean
language plpgsql stable security definer set search_path = public, extensions as $$
declare x record; here geography; a timestamptz; f timestamptz := (p_day + time '11:00') at time zone 'Asia/Tokyo'; t timestamptz := (p_day + time '14:30') at time zone 'Asia/Tokyo'; cur timestamptz := f;
begin
  for x in select j.window_start as s, make_interval(mins => job_minutes(j.kind)) as m, l.position as p
             from jobs j join locations l on l.id = j.location_id join vehicles v on v.id = p_vehicle and v.company_id = j.company_id
            where (j.vehicle_id = p_vehicle or j.driver_id = p_driver) and j.status in ('assigned', 'on_site') and j.window_start is not null
              and coalesce(j.window_start, j.arrived_at, j.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
              and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
            order by j.window_end nulls last, j.window_start loop
    a := cur + case when here is null then interval '0' else make_interval(mins => go_min(here, x.p)) end;   -- could be there
    if least(x.s, t) - greatest(a, f) >= interval '40 minutes' then return false; end if;
    cur := greatest(cur, greatest(x.s, a) + x.m); here := x.p;
  end loop;
  return t - greatest(cur, f) < interval '40 minutes';
end $$;
revoke all on function van_no_lunch(uuid, uuid, date) from public, anon, authenticated;

-- Every van for one visit on its own day: how full that day is, whether the times clash, and how near its other visits are.
create or replace function vans_for_job(p_job uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare j jobs; site geography; d date; f timestamptz; t timestamptz; out jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '作業が見つかりません'; end if;
  select position into site from locations where id = j.location_id;
  d := job_day(j); f := j.window_start; t := coalesce(j.window_end, j.window_start + interval '1 hour');
  select coalesce(jsonb_agg(jsonb_build_object('vehicle_id', q.id, 'vehicle', q.name, 'ink', q.ink, 'driver', q.driver, 'off', q.off, 'n', q.n, 'first', q.first, 'last', q.last,
                    'clash', q.clash, 'km', q.km) order by q.off, q.clash is not null, q.km nulls last, q.n, van_no(q.name), q.name), '[]') into out
  from (
    select v.id, v.name, v.ink,
           (select display_name from members where user_id = dr.id) as driver,
           extract(dow from d)::smallint = any(v.rest_days) as off,
           o.n, o.first, o.last, o.clash, o.km
      from vehicles v cross join lateral (select van_driver(v.id) as id) dr cross join lateral (
        select count(*)::int as n, min(x.window_start) as first, max(coalesce(x.window_end, x.window_start)) as last,
               -- does not fit: name the visit nearest in time
               case when f is not null and van_late(v.id, dr.id, d, j.id, true) > van_late(v.id, dr.id, d, j.id, false)
                    then (array_agg(l.name order by abs(extract(epoch from x.window_start - f))) filter (where x.window_start is not null))[1] end as clash,
               round((min(st_distance(l.position, site)) / 1000)::numeric, 1) as km
          from jobs x join locations l on l.id = x.location_id
         where x.company_id = j.company_id and (x.vehicle_id = v.id or x.driver_id = dr.id) and x.id <> j.id and x.status in ('assigned', 'on_site') and job_day(x) = d) o
     where v.company_id = j.company_id and v.retired_on is null and v.locked_reason is null) q;
  return out;
end $$;

-- Visits per day, for the strip above the schedule. n = still on, open = no van yet.
create or replace function job_days(p_from date, p_days int default 7) returns table (day date, n int, open int)
language sql stable security invoker set search_path = public as $$
  select g::date, count(j.id)::int, (count(j.id) filter (where j.status = 'open'))::int
    from generate_series(p_from, p_from + least(greatest(p_days, 1), 31) - 1, interval '1 day') g
    left join jobs j on j.company_id = my_company() and j.status <> 'cancelled' and job_on(j, g::date)
     and coalesce(j.window_start, j.arrived_at, j.created_at) >= (p_from - 7)::timestamp at time zone 'Asia/Tokyo'
     and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_from + 32)::timestamp at time zone 'Asia/Tokyo'
   where is_manager()
   group by 1 order by 1 $$;
revoke all on function vans_for_job(uuid), job_days(date, int) from public, anon;
grant execute on function vans_for_job(uuid), job_days(date, int) to authenticated;
