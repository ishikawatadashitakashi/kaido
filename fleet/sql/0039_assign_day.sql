-- 0039: give every visit still without a van on a coming day to one, in one step, after seeing the proposal.
-- Same facts as vans_for_job (0038): never a clash, near the van's other visits that day, and spread evenly.
-- p_save false makes the whole plan and then undoes it, so what is shown is exactly what saving does.
create or replace function assign_day(p_day date, p_save boolean default false) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); today date := (now() at time zone 'Asia/Tokyo')::date; j record; b jsonb; got jsonb := '[]'; none jsonb := '[]'; r jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_day is null or p_day <= today then raise exception '明日以降の日付を選択してください'; end if;
  -- One plan at a time per company, shared with plan_inspections, so two managers can't fill the same van twice.
  perform pg_advisory_xact_lock(hashtextextended('plan' || co::text, 0));
  begin
    for j in select x.id, x.window_start, x.window_end, x.title, l.name as site from jobs x join locations l on l.id = x.location_id
              where x.company_id = co and x.status = 'open' and job_day(x) = p_day
                and coalesce(x.window_start, x.arrived_at, x.created_at) >= p_day::timestamp at time zone 'Asia/Tokyo'
                and coalesce(x.window_start, x.arrived_at, x.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
              order by x.window_start nulls last, x.id limit 100
    loop
      select v into b from jsonb_array_elements(vans_for_job(j.id)) v
       where v->>'clash' is null and v->>'driver' is not null and (v->>'n')::int < 10
       -- one visit already on the van counts like 1.5 km; an empty van like 4 km away
       order by coalesce((v->>'km')::numeric, 4) + (v->>'n')::int * 1.5, v->>'vehicle' limit 1;
      if b is null then none := none || jsonb_build_object('id', j.id, 'site', j.site, 'start', j.window_start);
      else
        r := assign_job(j.id, (b->>'vehicle_id')::uuid);
        got := got || jsonb_build_object('id', j.id, 'site', j.site, 'title', j.title, 'start', j.window_start, 'end', j.window_end,
                                         'vehicle', b->>'vehicle', 'ink', b->>'ink', 'driver', r->>'driver');
      end if;
    end loop;
    if not p_save then raise exception using errcode = 'KF001', message = 'preview'; end if;
  exception when sqlstate 'KF001' then null;   -- undoes the assignments; the lists above stay
  end;
  return jsonb_build_object('day', p_day, 'assigned', got, 'left', none);
end $$;
revoke all on function assign_day(date, boolean) from public, anon;
grant execute on function assign_day(date, boolean) to authenticated;
