-- 0038: give a van to a visit on a coming day, and see at a glance which days still have visits without one.
-- 近い車両 works from where the vans are now, so it only made sense today; a visit next week could not be assigned at all.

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
  select coalesce(jsonb_agg(jsonb_build_object('vehicle_id', q.id, 'vehicle', q.name, 'ink', q.ink, 'driver', q.driver, 'n', q.n, 'first', q.first, 'last', q.last,
                    'clash', q.clash, 'km', q.km) order by q.clash is not null, q.km nulls last, q.n, van_no(q.name), q.name), '[]') into out
  from (
    select v.id, v.name, v.ink,
           -- the driver assign_job would put on it: the last active person to check in with this van
           (select m.display_name from checks c join members m on m.user_id = c.driver_id and m.active
             where c.vehicle_id = v.id and c.kind = 'pre' order by c.checked_at desc limit 1) as driver,
           o.n, o.first, o.last, o.clash, o.km
      from vehicles v cross join lateral (
        select count(*)::int as n, min(x.window_start) as first, max(coalesce(x.window_end, x.window_start)) as last,
               (array_agg(l.name order by x.window_start) filter (where f is not null and x.window_start is not null
                  and tstzrange(x.window_start, greatest(coalesce(x.window_end, x.window_start + interval '1 hour'), x.window_start)) && tstzrange(f, greatest(t, f))))[1] as clash,
               round((min(st_distance(l.position, site)) / 1000)::numeric, 1) as km
          from jobs x join locations l on l.id = x.location_id
         where x.company_id = j.company_id and x.vehicle_id = v.id and x.id <> j.id and x.status in ('assigned', 'on_site') and job_day(x) = d) o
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
