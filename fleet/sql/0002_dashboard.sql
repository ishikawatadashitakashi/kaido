-- Kaidō Fleet: read functions for the manager dashboard (respect row-level security)

-- Every van's GPS track for one day: [{vehicle_id, driver, ink, points:[[epoch_ms, lon, lat, kmh], ...]}]
create or replace function day_tracks(p_day date) returns json
language sql stable security invoker set search_path = public as $$
  select coalesce(json_agg(x order by x.vehicle), '[]'::json) from (
    select v.id vehicle_id, v.name vehicle, v.ink, m.display_name driver,
      (select json_agg(json_build_array(
          (extract(epoch from p.t) * 1000)::bigint,
          round(st_x(p.position::geometry)::numeric, 6),
          round(st_y(p.position::geometry)::numeric, 6),
          round(coalesce(p.speed_kmh, 0)::numeric, 1)) order by p.t)
       from drive_points p join drives d2 on d2.id = p.drive_id
       where d2.vehicle_id = v.id and (d2.started_at at time zone 'Asia/Tokyo')::date = p_day) points
    from vehicles v
    left join lateral (select driver_id from drives d where d.vehicle_id = v.id
      and (d.started_at at time zone 'Asia/Tokyo')::date = p_day order by started_at desc limit 1) last on true
    left join members m on m.user_id = last.driver_id
  ) x where x.points is not null
$$;

create or replace function day_speed_events(p_day date) returns json
language sql stable security invoker set search_path = public as $$
  select coalesce(json_agg(json_build_object(
    'id', s.id, 'vehicle_id', s.vehicle_id, 'limit_kmh', s.limit_kmh, 'max_speed_kmh', s.max_speed_kmh,
    'started_at', s.started_at, 'road_name', s.road_name,
    'path', (st_asgeojson(s.path::geometry)::json)->'coordinates')), '[]'::json)
  from speed_events s where (s.started_at at time zone 'Asia/Tokyo')::date = p_day and s.path is not null
$$;

-- Legal check records for export (all fields the rules require)
create or replace function check_records(p_from date, p_to date) returns table (
  checked_at timestamptz, kind check_kind, driver text, vehicle text, plate text, method check_method,
  alcohol_mg_per_l numeric, feeling_ok boolean, inspection_ok boolean, confirmed text, confirmed_at timestamptz, instruction text)
language sql stable security invoker set search_path = public as $$
  select c.checked_at, c.kind, d.display_name, v.name, v.plate, c.method, c.alcohol_mg_per_l, c.feeling_ok, c.inspection_ok,
         m.display_name, c.confirmed_at, c.instruction
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  left join members m on m.user_id = c.confirmed_by
  where (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
  order by c.checked_at desc
$$;

-- Close a speeding or other alert with a coaching note
create or replace function resolve_alert(alert_id uuid, note text) returns void
language plpgsql security definer set search_path = public as $$
declare a alerts;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into a from alerts where id = alert_id and company_id = my_company();
  if a.id is null then raise exception '見つかりません'; end if;
  if a.kind in ('alcohol','inspection') then
    perform confirm_check(a.ref_id, note, false);
  else
    update alerts set resolved_at = now(), resolved_by = auth.uid() where id = alert_id;
    if a.kind = 'speeding' then update speed_events set coaching_note = note where id = a.ref_id; end if;
  end if;
end $$;

-- Daily job: alerts for shaken / inspection / insurance due within 30 days (run by pg_cron)
create or replace function raise_due_date_alerts() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into alerts (company_id, kind, vehicle_id, title, body)
  select v.company_id, 'due_date', v.id, format('%s %sまで%s日', v.name, x.label, x.due - current_date), to_char(x.due, 'FMMM月FMDD日') || 'まで'
  from vehicles v
  cross join lateral (values ('車検', 'Shaken', v.shaken_due), ('定期点検', '12-month inspection', v.periodic_inspection_due), ('保険', 'Insurance', v.insurance_due)) x(label, label_en, due)
  where x.due is not null and x.due - current_date in (30, 14, 7, 1)
    and not exists (select 1 from alerts a where a.vehicle_id = v.id and a.kind = 'due_date' and a.created_at::date = current_date and a.title like '%' || x.label || '%');
  get diagnostics n = row_count;
  return n;
end $$;

-- Expose tables and functions to signed-in users through the API (row-level security still applies).
-- Needed on projects created without "Grant API access to new tables automatically".
grant usage on schema public to anon, authenticated;
grant select, insert, update on all tables in schema public to authenticated;
grant usage on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
revoke delete on all tables in schema public from authenticated;
