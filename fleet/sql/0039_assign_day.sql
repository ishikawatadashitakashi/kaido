-- 0039: give every visit still without a van on a coming day to one, in one step, after seeing the proposal.
-- Same facts as vans_for_job (0038): every visit still reached in time, near the van's other visits that day, and spread evenly.
-- p_save false makes the whole plan and then undoes it, so what is shown is exactly what saving does.
-- a van that can be sent that day: it has a driver, isn't off and isn't locked
do $$ begin create type kf_van as (vehicle_id uuid, driver_id uuid, name text, ink text); exception when duplicate_object then null; end $$;
-- p_expect = what was on screen ([{id, vehicle_id, start}]). If the plan has changed since, nothing is saved.
drop function if exists assign_day(date, boolean);
create or replace function assign_day(p_day date, p_save boolean default false, p_expect jsonb default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); today date := (now() at time zone 'Asia/Tokyo')::date; j record; b jsonb; got jsonb := '[]'; none jsonb := '[]'; r jsonb; c record; vans kf_van[]; hungry jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_day is null or p_day <= today then raise exception '明日以降の日付を選択してください'; end if;
  vans := array(select row(v.id, d.id, v.name, v.ink)::kf_van from vehicles v cross join lateral (select van_driver(v.id) as id) d
                 where v.company_id = co and v.retired_on is null and v.locked_reason is null and d.id is not null and not extract(dow from p_day)::smallint = any(v.rest_days));
  -- One plan at a time per company, shared with plan_inspections, so two managers can't fill the same van twice.
  perform pg_advisory_xact_lock(hashtextextended('plan' || co::text, 0));
  begin
    for j in select x.id, x.window_start, x.window_end, x.title, l.name as site, l.position from jobs x join locations l on l.id = x.location_id
              where x.company_id = co and x.status = 'open' and job_day(x) = p_day
                and coalesce(x.window_start, x.arrived_at, x.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
                and coalesce(x.window_start, x.arrived_at, x.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
              order by x.window_start nulls last, x.id limit 100
    loop
      b := null;
      for c in
        select w.*, coalesce(q.n, 0) as n from unnest(vans) w
        cross join lateral (select count(*)::int as n, min(st_distance(l.position, j.position)) / 1000 as km from jobs x join locations l on l.id = x.location_id
          where x.company_id = co and (x.vehicle_id = w.vehicle_id or x.driver_id = w.driver_id) and x.status in ('assigned', 'on_site')
            and coalesce(x.window_start, x.arrived_at, x.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
            and coalesce(x.window_start, x.arrived_at, x.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo') q
        where q.n < 10
        -- one visit already on the van counts like 1.5 km; an empty van like 4 km away
        order by coalesce(q.km, 4) + q.n * 1.5, van_no(w.name), w.name
      loop   -- the first one in that order that can still make it
        if j.window_start is null or van_late(c.vehicle_id, c.driver_id, p_day, j.id, true) <= van_late(c.vehicle_id, c.driver_id, p_day, j.id, false) then
          b := jsonb_build_object('vehicle_id', c.vehicle_id, 'vehicle', c.name, 'ink', c.ink); exit; end if;
      end loop;
      if b is null then none := none || jsonb_build_object('id', j.id, 'site', j.site, 'start', j.window_start,
        -- nobody to send, or everybody full
        'why', case when cardinality(vans) > 0 then 'full' else 'nobody' end);
      else
        r := assign_job(j.id, (b->>'vehicle_id')::uuid);
        got := got || jsonb_build_object('id', j.id, 'site', j.site, 'title', j.title, 'start', j.window_start, 'end', j.window_end,
                                         'vehicle_id', b->>'vehicle_id', 'vehicle', b->>'vehicle', 'ink', b->>'ink', 'driver', r->>'driver');
      end if;
    end loop;
    if p_save and p_expect is not null and
       (select jsonb_agg(jsonb_build_array(x->>'id', x->>'vehicle_id', (x->>'start')::timestamptz) order by x->>'id') from jsonb_array_elements(got) x) is distinct from
       (select jsonb_agg(jsonb_build_array(x->>'id', x->>'vehicle_id', (x->>'start')::timestamptz) order by x->>'id') from jsonb_array_elements(p_expect) x) then
      raise exception using errcode = 'KF002', message = '確認している間に予定が変わりました。新しい案を確認してください'; end if;
    select coalesce(jsonb_agg(w.name order by van_no(w.name), w.name), '[]') into hungry from unnest(vans) w
     where exists (select 1 from jsonb_array_elements(got) g where g->>'vehicle_id' = w.vehicle_id::text) and van_no_lunch(w.vehicle_id, w.driver_id, p_day);
    if not p_save then raise exception using errcode = 'KF001', message = 'preview'; end if;
  exception when sqlstate 'KF001' then null;   -- undoes the assignments; the lists above stay
  end;
  return jsonb_build_object('day', p_day, 'assigned', got, 'left', none, 'no_lunch', coalesce(hungry, '[]'),
    'holiday', exists (select 1 from company_holidays h where h.company_id = co and h.day = p_day));
end $$;
revoke all on function assign_day(date, boolean, jsonb) from public, anon;
grant execute on function assign_day(date, boolean, jsonb) to authenticated;
