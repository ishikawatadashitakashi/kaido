-- Kaidō Fleet 0013: company rule for 速度超過, plus fixes found by the full function test.
-- Safe to run more than once.

-- ---------- 速度超過のルール (per company) ----------
alter table companies add column if not exists speed_margin_kmh int not null default 10;
alter table companies add column if not exists speed_min_seconds int not null default 10;
do $$ begin
  alter table companies add constraint companies_speed_rule_check
    check (speed_margin_kmh between 0 and 40 and speed_min_seconds between 0 and 300);
exception when duplicate_object then null; end $$;

create or replace function speed_rule() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('margin_kmh', speed_margin_kmh, 'min_seconds', speed_min_seconds)
  from companies where id = my_company();
$$;

create or replace function set_speed_rule(p_margin_kmh int, p_min_seconds int) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_margin_kmh is null or p_margin_kmh < 0 or p_margin_kmh > 40 then raise exception '超過速度は 0〜40 km/h で指定してください'; end if;
  if p_min_seconds is null or p_min_seconds < 0 or p_min_seconds > 300 then raise exception '継続時間は 0〜300 秒で指定してください'; end if;
  update companies set speed_margin_kmh = p_margin_kmh, speed_min_seconds = p_min_seconds where id = my_company();
  return speed_rule();
end $$;

-- detect_speeding now reads the company's rule (the arguments still override it when given).
-- Re-running it on a drive no longer leaves duplicate or orphaned speeding alerts.
create or replace function detect_speeding(p_drive uuid, margin_kmh int default null, min_seconds int default null)
returns int language plpgsql security definer set search_path = public as $$
declare d drives; n int := 0; m int; s int;
begin
  select * into d from drives where id = p_drive;
  if d.id is null then return 0; end if;
  select coalesce(margin_kmh, c.speed_margin_kmh, 10), coalesce(min_seconds, c.speed_min_seconds, 10)
    into m, s from companies c where c.id = d.company_id;
  delete from alerts a where a.kind = 'speeding' and a.resolved_at is null
    and a.ref_id in (select id from speed_events where drive_id = p_drive);
  delete from speed_events se where se.drive_id = p_drive
    and not exists (select 1 from alerts a where a.ref_id = se.id);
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
    select *, (speed_kmh >= maxspeed_kmh + m) as over from matched
  ), runs as (
    select *, sum(case when over then 0 else 1 end) over (order by t) as grp from flagged
  ), stretches as (
    select min(t) st, max(t) en, max(speed_kmh) top, max(maxspeed_kmh) lim, max(name) road,
           st_makeline(position::geometry order by t)::geography path, count(*) c
    from runs where over group by grp
  )
  insert into speed_events (company_id, drive_id, vehicle_id, driver_id, started_at, ended_at, road_name, limit_kmh, max_speed_kmh, path)
  select d.company_id, d.id, d.vehicle_id, d.driver_id, st, en, road, lim, top, case when c > 1 then path end
  from stretches where extract(epoch from en - st) >= s
    and not exists (select 1 from speed_events x where x.drive_id = p_drive and x.started_at = stretches.st);
  get diagnostics n = row_count;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
  select se.company_id, 'speeding', se.vehicle_id, se.driver_id, se.id,
         format('%s %s %s km/h（制限%s）', v.name, coalesce(se.road_name, ''), round(se.max_speed_kmh), se.limit_kmh),
         format('%s から %s 秒超過', to_char(se.started_at at time zone 'Asia/Tokyo', 'HH24:MI'),
                extract(epoch from se.ended_at - se.started_at)::int)
  from speed_events se join vehicles v on v.id = se.vehicle_id
  where se.drive_id = p_drive and not exists (select 1 from alerts a where a.ref_id = se.id);
  return n;
end $$;

-- ---------- Fixes from the test ----------
-- create_job: a visit window must end after it starts.
create or replace function create_job(p_location uuid, p_kind text, p_title text, p_priority text default 'scheduled',
                                      p_window_start timestamptz default null, p_window_end timestamptz default null,
                                      p_equipment uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); id uuid; due timestamptz; today date := (now() at time zone 'Asia/Tokyo')::date;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if not exists (select 1 from locations where locations.id = p_location and company_id = co) then raise exception '現場が見つかりません'; end if;
  if p_window_start is not null and p_window_end is not null and p_window_end <= p_window_start then
    raise exception '訪問時間の終わりは始まりより後にしてください'; end if;
  if p_equipment is not null and not exists (select 1 from equipment e where e.id = p_equipment and e.location_id = p_location) then
    raise exception 'この現場の機器ではありません'; end if;
  if coalesce(btrim(p_title), '') = '' then raise exception '内容を入力してください'; end if;
  due := case p_priority
    when 'emergency' then now() + interval '4 hours'
    when 'same_day' then (today::timestamp + interval '19 hours') at time zone 'Asia/Tokyo'
    when 'next_day' then ((today + 1)::timestamp + interval '17 hours') at time zone 'Asia/Tokyo'
    else p_window_end end;
  insert into jobs (company_id, location_id, equipment_id, kind, priority, title, window_start, window_end, due_at, created_by)
  values (co, p_location, p_equipment, p_kind, coalesce(p_priority, 'scheduled'), p_title,
          coalesce(p_window_start, case when p_priority = 'emergency' then now() end), coalesce(p_window_end, due), due, auth.uid())
  returning jobs.id into id;
  return id;
end $$;

-- assign_job: the driver is whoever did the van's 乗車前 check on the job's day (not just "today"),
-- falling back to the van's most recent driver so a job booked for tomorrow still shows on a phone.
create or replace function assign_job(p_job uuid, p_vehicle uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); drv uuid; v vehicles; j jobs; jd date;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into v from vehicles where id = p_vehicle and company_id = co;
  if v.id is null then raise exception '車両が見つかりません'; end if;
  if v.locked_reason is not null then raise exception '運転できない車両です'; end if;
  select * into j from jobs where id = p_job and company_id = co;
  if j.id is null then raise exception '作業が見つかりません'; end if;
  jd := (coalesce(j.window_start, j.due_at, now()) at time zone 'Asia/Tokyo')::date;
  select c.driver_id into drv from checks c where c.vehicle_id = v.id and c.kind = 'pre'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = jd order by c.checked_at desc limit 1;
  if drv is null then
    select c.driver_id into drv from checks c join members m on m.user_id = c.driver_id and m.active
    where c.vehicle_id = v.id and c.kind = 'pre' order by c.checked_at desc limit 1;
  end if;
  update jobs set vehicle_id = v.id, driver_id = drv, assigned_at = now(), status = 'assigned'
  where id = p_job and company_id = co and status in ('open', 'assigned');
  if not found then raise exception 'この作業は割り当てできません'; end if;
  return jsonb_build_object('vehicle', v.name, 'driver', (select display_name from members where user_id = drv));
end $$;

-- cancel_job: say so when nothing was cancelled (already done, or not this company's).
create or replace function cancel_job(p_job uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  update jobs set status = 'cancelled' where id = p_job and company_id = my_company() and status in ('open', 'assigned');
  if not found then raise exception 'この作業は取り消せません'; end if;
end $$;

revoke all on function speed_rule(), set_speed_rule(int, int) from public, anon;
grant execute on function speed_rule(), set_speed_rule(int, int) to authenticated;
revoke all on function detect_speeding(uuid, int, int) from public, anon, authenticated;

-- ---------- Live arrival / finish while the shift is still running ----------
-- Before, visits were only matched when the shift ended (finish_drive). The phone now calls this
-- after each GPS upload: if the van has been nearly still (< 3 km/h) for 3+ minutes within 80 m of an
-- assigned job's site, the job becomes 作業中 with that arrival time; once the van has left the site
-- (more than 150 m away and moving), the job becomes 完了 at the last point it was there.
-- finish_drive's stop detection later fills in the exact stop for the record.
create or replace function live_visits(p_drive uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d drives; j record; last_pt record; still_from timestamptz; left_pt timestamptz; changed int := 0;
begin
  select * into d from drives where id = p_drive and company_id = my_company();
  if d.id is null then raise exception '見つかりません'; end if;
  if d.driver_id <> auth.uid() and not is_manager() then raise exception '自分の運転だけ更新できます'; end if;
  select t, position, coalesce(speed_kmh, 0) v into last_pt from drive_points where drive_id = p_drive order by t desc limit 1;
  if last_pt.t is null then return jsonb_build_object('changed', 0); end if;

  for j in
    select jb.id, jb.status, l.position site, greatest(l.radius_m, 80) r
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
      if still_from is not null and last_pt.t - still_from >= interval '3 minutes' then
        update jobs set status = 'on_site', arrived_at = coalesce(arrived_at, still_from) where id = j.id and status = 'assigned';
        changed := changed + 1;
      end if;
    elsif j.status = 'on_site' and not st_dwithin(last_pt.position, j.site, 150) and last_pt.v >= 5 then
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
