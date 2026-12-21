-- Kaidō Fleet: alert and error texts in Japanese only. Safe to run more than once.

create or replace function join_company(code text, name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  select id into c from companies where invite_code = upper(code);
  if c is null then raise exception '招待コードが正しくありません'; end if;
  insert into members (user_id, company_id, display_name) values (auth.uid(), c, name)
    on conflict (user_id) do update set company_id = excluded.company_id, display_name = excluded.display_name;
  return c;
end $$;

create or replace function on_check_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare vname text; dname text;
begin
  select name into vname from vehicles where id = new.vehicle_id;
  select display_name into dname from members where user_id = new.driver_id;
  if new.alcohol_mg_per_l > 0 then
    insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
    values (new.company_id, 'alcohol', new.vehicle_id, new.driver_id, new.id,
            format('%s %s %s mg/L', vname, dname, to_char(new.alcohol_mg_per_l, 'FM0.00')),
            'アルコール検知。管理者が確認し指示を記録するまで運転不可。');
    if new.kind = 'pre' then
      update vehicles set locked_reason = 'alcohol', locked_at = now() where id = new.vehicle_id;
    end if;
  end if;
  if not new.inspection_ok or not new.feeling_ok then
    insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
    values (new.company_id, 'inspection', new.vehicle_id, new.driver_id, new.id,
            format('%s 点検で要確認', vname), coalesce(new.inspection->>'note', '体調または点検項目に問題あり'));
  end if;
  return new;
end $$;

create or replace function confirm_check(check_id uuid, instruction_text text, unlock boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare ch checks;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into ch from checks where id = check_id and company_id = my_company();
  if ch.id is null then raise exception '見つかりません'; end if;
  update checks set confirmed_by = auth.uid(), confirmed_at = now(), instruction = instruction_text where id = check_id;
  update alerts set resolved_at = now(), resolved_by = auth.uid() where ref_id = check_id and resolved_at is null;
  if unlock then update vehicles set locked_reason = null, locked_at = null where id = ch.vehicle_id; end if;
end $$;

create or replace function detect_speeding(p_drive uuid, margin_kmh int default 10, min_seconds int default 10)
returns int language plpgsql security definer set search_path = public as $$
declare d drives; n int := 0;
begin
  select * into d from drives where id = p_drive;
  delete from speed_events where drive_id = p_drive;
  with matched as (
    select p.t, p.position, p.speed_kmh, r.maxspeed_kmh, r.name
    from drive_points p
    cross join lateral (
      select maxspeed_kmh, name from road_limits rl
      where st_dwithin(rl.geom, p.position, 20)
      order by rl.geom <-> p.position limit 1
    ) r
    where p.drive_id = p_drive and coalesce(p.h_accuracy_m, 0) < 25 and p.speed_kmh is not null
  ), flagged as (
    select *, (speed_kmh >= maxspeed_kmh + margin_kmh) as over from matched
  ), runs as (
    select *, sum(case when over then 0 else 1 end) over (order by t) as grp from flagged
  ), stretches as (
    select min(t) s, max(t) e, max(speed_kmh) top, max(maxspeed_kmh) lim, max(name) road,
           st_makeline(position::geometry order by t)::geography path, count(*) c
    from runs where over group by grp
  )
  insert into speed_events (company_id, drive_id, vehicle_id, driver_id, started_at, ended_at, road_name, limit_kmh, max_speed_kmh, path)
  select d.company_id, d.id, d.vehicle_id, d.driver_id, s, e, road, lim, top, case when c > 1 then path end
  from stretches where extract(epoch from e - s) >= min_seconds;
  get diagnostics n = row_count;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
  select se.company_id, 'speeding', se.vehicle_id, se.driver_id, se.id,
         format('%s %s %s km/h（制限%s）', v.name, coalesce(se.road_name, ''), round(se.max_speed_kmh), se.limit_kmh),
         format('%s から %s 秒超過', to_char(se.started_at at time zone 'Asia/Tokyo', 'HH24:MI'),
                extract(epoch from se.ended_at - se.started_at)::int)
  from speed_events se join vehicles v on v.id = se.vehicle_id where se.drive_id = p_drive;
  return n;
end $$;

create or replace function finish_drive(p_drive uuid) returns json
language plpgsql security definer set search_path = public as $$
declare d drives; line geography; sp int; st int;
begin
  select * into d from drives where id = p_drive and company_id = my_company();
  if d.id is null then raise exception '見つかりません'; end if;
  select st_makeline(position::geometry order by t)::geography into line from drive_points where drive_id = p_drive;
  update drives set
    route = case when st_npoints(line::geometry) > 1 then st_simplify(line::geometry, 0.00005)::geography end,
    distance_m = coalesce(st_length(line), 0),
    ended_at = coalesce(ended_at, (select max(t) from drive_points where drive_id = p_drive))
  where id = p_drive;
  st := detect_stops(p_drive);
  sp := detect_speeding(p_drive);
  return json_build_object('stops', st, 'speeding', sp);
end $$;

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
