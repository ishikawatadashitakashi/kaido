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
    -- city driving as in nearby_vans: 1.35 x the straight line at 18 km/h, at least 10 minutes; unknown = 20
    go := case when s.d is null then 20 else greatest(10, ceil(s.d * 1.35 / 1000 / 18 * 60))::int end;
    if jsonb_array_length(out) > 0 then t := fin + make_interval(mins => go); end if;
    -- Round to 10 minutes, keep lunch free, go round the other visits; again until nothing moves it any more.
    loop
      t := to_timestamp(ceil(extract(epoch from t) / 600) * 600);
      -- Nothing starts between 11:40 and 13:00, unless the day itself was asked to start then.
      if t > (p_day + p_start) at time zone 'Asia/Tokyo' and (t at time zone 'Asia/Tokyo')::time >= '11:40' and (t at time zone 'Asia/Tokyo')::time < '13:00' then
        t := (p_day + time '13:00') at time zone 'Asia/Tokyo'; end if;
      exit when p_vehicle is null;
      select coalesce(j.window_end, j.window_start + interval '1 hour') as till, l.position as pos into b from jobs j join locations l on l.id = j.location_id
       where j.company_id = co and (j.vehicle_id = p_vehicle or j.driver_id = drv) and j.status in ('assigned', 'on_site') and j.window_start is not null
         and tstzrange(j.window_start, coalesce(j.window_end, j.window_start + interval '1 hour')) && tstzrange(t, t + mins)
       order by 1 desc limit 1;
      exit when not found;
      busy_n := busy_n + 1;
      t := b.till + make_interval(mins => case when b.pos is null or s.position is null then 20 else greatest(10, ceil(st_distance(b.pos, s.position) * 1.35 / 1000 / 18 * 60))::int end);
    end loop;
    fin := t + mins;
    if (t at time zone 'Asia/Tokyo') > p_day + time '21:00' then raise exception 'この件数は1日に入りません。現場を減らすか、開始時刻を早めてください'; end if;
    select * into o from jobs where location_id = s.id and kind = 'inspection' and status in ('open', 'assigned') order by coalesce(window_start, due_at, created_at) desc limit 1;
    was := (coalesce(o.window_start, o.due_at, o.created_at) at time zone 'Asia/Tokyo')::date;
    jid := o.id;
    if p_save then
      if o.id is null then jid := create_job(s.id, 'inspection', '定期点検', 'scheduled', t, t + interval '1 hour', null);
      else update jobs set window_start = t, window_end = t + interval '1 hour', due_at = t + interval '1 hour', priority = 'scheduled',
                           vehicle_id = null, driver_id = null, assigned_at = null, status = 'open' where id = o.id; end if;
      if p_vehicle is not null then perform assign_job(jid, p_vehicle); end if;
    end if;
    out := out || jsonb_build_object('id', s.id, 'job', jid, 'site', s.name, 'address', s.address, 'open_hours', s.open_hours, 'start', t, 'end', t + interval '1 hour',
                                     'km', round((s.d / 1000)::numeric, 1), 'was', was, 'late', (fin at time zone 'Asia/Tokyo') > p_day + time '18:00');
    here := coalesce(s.position, here); rest := array_remove(rest, s.id);
  end loop;
  return jsonb_build_object('day', p_day, 'visits', out, 'moved', busy_n,
    -- visits that day with only a deadline have no hour to go round, so the page mentions them
    'untimed', (select count(*) from jobs j where p_vehicle is not null and j.company_id = co and (j.vehicle_id = p_vehicle or j.driver_id = drv)
                 and j.status = 'assigned' and j.window_start is null and (j.due_at at time zone 'Asia/Tokyo')::date = p_day),
    'holiday', exists (select 1 from company_holidays h where h.company_id = co and h.day = p_day));
end $$;
revoke all on function plan_inspections(uuid[], date, time, uuid, boolean) from public, anon;
grant execute on function plan_inspections(uuid[], date, time, uuid, boolean) to authenticated;
