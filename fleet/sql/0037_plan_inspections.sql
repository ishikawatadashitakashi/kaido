-- 0037: plan a day of regular inspections. Until now a site could show 点検 overdue and nothing helped book it:
-- each visit had to be typed in one by one, in an order the office worked out by hand.
-- Pick the sites, the day and (if known) the van; the server puts them in a sensible order, starting from the
-- office and always going to the nearest one next, and leaves room for the van's other visits that day.
-- p_save false only shows the plan. Safe to run more than once.
create or replace function plan_inspections(p_sites uuid[], p_day date, p_start time default '09:00', p_vehicle uuid default null, p_save boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); today date := (now() at time zone 'Asia/Tokyo')::date; here geography; rest uuid[]; s record; b record;
        t timestamptz; fin timestamptz; go int; jid uuid; out jsonb := '[]'; busy_n int := 0; name1 text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  rest := array(select distinct x from unnest(p_sites) x where x is not null);
  if cardinality(rest) = 0 then raise exception '現場を選択してください'; end if;
  if cardinality(rest) > 15 then raise exception '1日に組めるのは15か所までです'; end if;
  if p_day is null or p_day <= today then raise exception '明日以降の日付を選択してください'; end if;
  if p_day > today + 366 then raise exception '1年以内の日付を選択してください'; end if;
  if (select count(*) from locations where id = any(rest) and company_id = co and kind is not null) <> cardinality(rest) then raise exception '現場が見つかりません'; end if;
  if p_vehicle is not null and not exists (select 1 from vehicles where id = p_vehicle and company_id = co and retired_on is null) then raise exception '車両が見つかりません'; end if;
  -- Two managers, or a double press: the second one waits here and is then refused below.
  if p_save then perform 1 from locations where id = any(rest) order by id for update; end if;
  select l.name into name1 from jobs j join locations l on l.id = j.location_id
   where j.location_id = any(rest) and j.kind = 'inspection' and j.status in ('open', 'assigned', 'on_site') limit 1;
  if name1 is not null then raise exception '%はすでに点検の予定があります', name1; end if;

  select depot into here from offices where company_id = co and depot is not null order by created_at limit 1;
  t := (p_day + p_start) at time zone 'Asia/Tokyo';
  while cardinality(rest) > 0 loop
    select l.id, l.name, l.address, l.open_hours, l.position,
           case when here is null or l.position is null then null else st_distance(here, l.position) end as d
      into s from locations l where l.id = any(rest) order by d nulls last, l.name limit 1;
    -- city driving as in nearby_vans: 1.35 x the straight line at 18 km/h, at least 10 minutes; unknown = 20
    go := case when s.d is null then 20 else greatest(10, ceil(s.d * 1.35 / 1000 / 18 * 60))::int end;
    if jsonb_array_length(out) > 0 then t := fin + make_interval(mins => go); end if;
    t := to_timestamp(ceil(extract(epoch from t) / 600) * 600);
    -- Lunch: nothing starts between 11:40 and 13:00, unless the day itself was asked to start then.
    if jsonb_array_length(out) > 0 and (t at time zone 'Asia/Tokyo')::time >= '11:40' and (t at time zone 'Asia/Tokyo')::time < '13:00' then
      t := (p_day + time '13:00') at time zone 'Asia/Tokyo'; end if;
    if p_vehicle is not null then
      loop
        select j.window_end as till into b from jobs j where j.company_id = co and j.vehicle_id = p_vehicle and j.status in ('assigned', 'on_site')
           and j.window_start is not null and j.window_end is not null
           and tstzrange(j.window_start, j.window_end) && tstzrange(t, t + make_interval(mins => job_minutes('inspection')))
         order by j.window_end desc limit 1;
        exit when not found;
        busy_n := busy_n + 1;
        t := to_timestamp(ceil(extract(epoch from b.till + interval '10 minutes') / 600) * 600);
      end loop;
    end if;
    fin := t + make_interval(mins => job_minutes('inspection'));
    if (t at time zone 'Asia/Tokyo') > p_day + time '21:00' then raise exception 'この件数は1日に入りません。現場を減らすか、開始時刻を早めてください'; end if;
    if p_save then
      jid := create_job(s.id, 'inspection', '定期点検', 'scheduled', t, t + interval '1 hour', null);
      if p_vehicle is not null then perform assign_job(jid, p_vehicle); end if;
    end if;
    out := out || jsonb_build_object('id', s.id, 'job', jid, 'site', s.name, 'address', s.address, 'open_hours', s.open_hours, 'start', t, 'end', t + interval '1 hour',
                                     'km', round((s.d / 1000)::numeric, 1), 'late', (fin at time zone 'Asia/Tokyo') > p_day + time '18:00');
    here := coalesce(s.position, here); rest := array_remove(rest, s.id);
  end loop;
  return jsonb_build_object('day', p_day, 'visits', out, 'moved', busy_n,
    'holiday', exists (select 1 from company_holidays h where h.company_id = co and h.day = p_day));
end $$;
revoke all on function plan_inspections(uuid[], date, time, uuid, boolean) from public, anon;
grant execute on function plan_inspections(uuid[], date, time, uuid, boolean) to authenticated;
