-- 0037: plan a day of regular inspections. Until now a site could show 点検 overdue and nothing helped book it:
-- each visit had to be typed in one by one, in an order the office worked out by hand.
-- Pick the sites, the day and (if known) the van; the server puts them in a sensible order, starting from the
-- office and always going to the nearest one next, and leaves room for the van's other visits that day.
-- p_save false only shows the plan. Safe to run more than once.

-- Who drives a van on a coming day: the last active person to check in with it, as assign_job decides.
-- One person can be that for two vans, so clashes are checked for the person as well as the van.
create or replace function van_driver(p_vehicle uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select c.driver_id from checks c join members m on m.user_id = c.driver_id and m.active
   where c.vehicle_id = p_vehicle and c.kind = 'pre' order by c.checked_at desc limit 1 $$;
revoke all on function van_driver(uuid) from public, anon, authenticated;

-- Minutes between two places: 1.35 x the straight line at 18 km/h as in nearby_vans, at least 10; the same building = 0.
create or replace function go_min(a geography, b geography) returns int language sql immutable set search_path = public, extensions as $$
  select case when a is null or b is null then 20 when st_distance(a, b) < 100 then 0 else greatest(10, ceil(st_distance(a, b) * 1.35 / 1000 / 18 * 60))::int end $$;

-- The hours a van (and its driver) are taken on a day. A promise of two hours or less is kept free as a whole;
-- a wide one (午前中) only takes the time of the work itself, in the first gap inside its window.
drop function if exists van_busy(uuid, uuid, date);
create or replace function van_busy(p_vehicle uuid, p_driver uuid, p_day date) returns table (busy_from timestamptz, busy_to timestamptz, pos geography)
language plpgsql stable security definer set search_path = public, extensions as $$
declare x record; fs timestamptz[] := '{}'; ts timestamptz[] := '{}'; ps geography[] := '{}'; a timestamptz; nxt timestamptz;
begin
  for x in select j.window_start as s, coalesce(j.window_end, j.window_start + interval '1 hour') as e, make_interval(mins => job_minutes(j.kind) + 10) as m, l.position as p
             from jobs j join locations l on l.id = j.location_id join vehicles v on v.id = p_vehicle and v.company_id = j.company_id
            where (j.vehicle_id = p_vehicle or j.driver_id = p_driver) and j.status in ('assigned', 'on_site') and j.window_start is not null
              and coalesce(j.window_start, j.arrived_at, j.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
              and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
            order by coalesce(j.window_end, j.window_start + interval '1 hour') - j.window_start > interval '2 hours', 2, 1 loop
    a := x.s;
    if x.e - x.s > interval '2 hours' then
      loop
        select max(ts[i]) into nxt from generate_subscripts(fs, 1) i where fs[i] < a + x.m and ts[i] > a;
        exit when nxt is null or nxt >= x.e; a := nxt;
      end loop;
      x.e := a + x.m;
    else x.e := greatest(x.e, x.s + x.m - interval '10 minutes');   -- an install promised for 9:00-10:00 still takes its two hours
    end if;
    fs := fs || a; ts := ts || x.e; ps := ps || x.p;
  end loop;
  return query select fs[i], ts[i], ps[i] from generate_subscripts(fs, 1) i;
end $$;
revoke all on function go_min(geography, geography), van_busy(uuid, uuid, date) from public, anon, authenticated;

create or replace function plan_inspections(p_sites uuid[], p_day date, p_start time default '09:00', p_vehicle uuid default null, p_save boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); today date := (now() at time zone 'Asia/Tokyo')::date; here geography; rest uuid[]; s record; b record;
        t timestamptz; fin timestamptz; go int; jid uuid; out jsonb := '[]'; busy_n int := 0; drv uuid; o jobs; was date; mins interval := make_interval(mins => job_minutes('inspection'));
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  rest := array(select distinct x from unnest(p_sites) x where x is not null);
  if cardinality(rest) = 0 then raise exception '現場を選択してください'; end if;
  if cardinality(rest) > 15 then raise exception '1日に組めるのは15か所までです'; end if;
  if p_day is null or p_day <= today then raise exception '明日以降の日付を選択してください'; end if;
  if p_day > today + 366 then raise exception '1年以内の日付を選択してください'; end if;
  if (select count(*) from locations where id = any(rest) and company_id = co and kind is not null) <> cardinality(rest) then raise exception '現場が見つかりません'; end if;
  if p_vehicle is not null and not exists (select 1 from vehicles where id = p_vehicle and company_id = co and retired_on is null) then raise exception '車両が見つかりません'; end if;
  if exists (select 1 from vehicles where id = p_vehicle and locked_reason is not null) then raise exception '運転できない車両です'; end if;
  -- One plan at a time per company (assign_day takes the same lock): the second manager waits, then sees the first one's visits.
  if p_save then perform pg_advisory_xact_lock(hashtextextended('plan' || co::text, 0)); end if;
  -- A visit still to come is refused, with its date. One left over from an earlier day is moved to this day instead.
  select l.name, (coalesce(j.window_start, j.due_at, j.created_at) at time zone 'Asia/Tokyo')::date as d, j.status into b
    from jobs j join locations l on l.id = j.location_id
   where j.location_id = any(rest) and j.kind = 'inspection'
     and (j.status = 'on_site' or j.status in ('open', 'assigned') and (coalesce(j.window_start, j.due_at, j.created_at) at time zone 'Asia/Tokyo')::date >= today) limit 1;
  if found then
    if b.status = 'on_site' then raise exception '%は点検の作業中です', b.name; end if;
    raise exception '%は%に点検の予定があります', b.name, to_char(b.d, 'FMMM月FMDD日');
  end if;

  drv := van_driver(p_vehicle);
  -- From the van's own office, else the company's first one.
  select f.depot into here from offices f where f.company_id = co and f.depot is not null
   order by f.id = (select office_id from vehicles where id = p_vehicle) desc nulls last, f.created_at limit 1;
  t := (p_day + p_start) at time zone 'Asia/Tokyo';
  while cardinality(rest) > 0 loop
    select l.id, l.name, l.address, l.open_hours, l.position,
           case when here is null or l.position is null then null else st_distance(here, l.position) end as d
      into s from locations l where l.id = any(rest) order by d nulls last, l.name limit 1;
    go := go_min(here, s.position);
    if jsonb_array_length(out) > 0 then t := fin + make_interval(mins => go); end if;
    -- Round to 10 minutes, keep lunch free, go round the other visits; again until nothing moves it any more.
    loop
      t := to_timestamp(ceil(extract(epoch from t) / 600) * 600);
      -- Nothing starts between 11:40 and 13:00, unless the day itself was asked to start then.
      if t > (p_day + p_start) at time zone 'Asia/Tokyo' and (t at time zone 'Asia/Tokyo')::time >= '11:40' and (t at time zone 'Asia/Tokyo')::time < '13:00' then
        t := (p_day + time '13:00') at time zone 'Asia/Tokyo'; end if;
      exit when p_vehicle is null;
      select y.busy_to as till, y.pos into b from van_busy(p_vehicle, drv, p_day) y where y.busy_from < t + mins and y.busy_to > t order by y.busy_to desc limit 1;
      exit when not found;
      busy_n := busy_n + 1;
      t := b.till + make_interval(mins => greatest(10, go_min(b.pos, s.position)));
    end loop;
    fin := t + mins;
    if (t at time zone 'Asia/Tokyo') > p_day + time '21:00' then raise exception 'この件数は1日に入りません。現場を減らすか、開始時刻を早めてください'; end if;
    select * into o from jobs where location_id = s.id and kind = 'inspection' and status in ('open', 'assigned') order by coalesce(window_start, due_at, created_at) desc limit 1;
    was := (coalesce(o.window_start, o.due_at, o.created_at) at time zone 'Asia/Tokyo')::date;
    jid := o.id;
    if p_save then
      if o.id is null then jid := create_job(s.id, 'inspection', '定期点検', 'scheduled', t, t + interval '1 hour', null);
        if p_vehicle is not null then perform assign_job(jid, p_vehicle); end if;
      else   -- day and van in one change, so a driver who keeps the visit hears that the day moved, not that it is gone
        update jobs set window_start = t, window_end = t + interval '1 hour', due_at = t + interval '1 hour', priority = 'scheduled', vehicle_id = p_vehicle, driver_id = drv,
               assigned_at = case when p_vehicle is null then null else now() end, status = case when p_vehicle is null then 'open' else 'assigned' end where id = o.id;
      end if;
    end if;
    out := out || jsonb_build_object('id', s.id, 'job', jid, 'site', s.name, 'address', s.address, 'open_hours', s.open_hours, 'start', t, 'end', t + interval '1 hour',
                                     'km', round((s.d / 1000)::numeric, 1), 'was', was, 'unassigned', o.vehicle_id is not null and p_vehicle is null, 'late', (fin at time zone 'Asia/Tokyo') > p_day + time '18:00');
    here := coalesce(s.position, here); rest := array_remove(rest, s.id);
  end loop;
  return jsonb_build_object('day', p_day, 'visits', out, 'moved', busy_n, 'off', exists (select 1 from vehicles where id = p_vehicle and extract(dow from p_day)::smallint = any(rest_days)),
    -- visits that day with only a deadline have no hour to go round, so the page mentions them
    'untimed', (select count(*) from jobs j where p_vehicle is not null and j.company_id = co and (j.vehicle_id = p_vehicle or j.driver_id = drv)
                 and j.status = 'assigned' and j.window_start is null and (j.due_at at time zone 'Asia/Tokyo')::date = p_day),
    'holiday', exists (select 1 from company_holidays h where h.company_id = co and h.day = p_day));
end $$;
revoke all on function plan_inspections(uuid[], date, time, uuid, boolean) from public, anon;
grant execute on function plan_inspections(uuid[], date, time, uuid, boolean) to authenticated;
