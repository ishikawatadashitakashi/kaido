-- 0028: rows the phone writes may only point at things of its own company (found by the SQL test suite).
-- The phone writes checks, drives, stops and incidents straight into the tables. RLS already checks
-- company_id and driver_id, but not the van, detector, site or drive the row points at, so a phone
-- could file a check on another company's van. This trigger refuses any such row. Safe to run again.
-- Also: drivers may only end their own open or recent drives, add points inside a recent drive's
-- time, and no longer write speed events (the server makes those from the points).

create or replace function fleet_same_company() returns trigger
language plpgsql security definer set search_path = public as $$
declare r jsonb := to_jsonb(new); co uuid := (to_jsonb(new)->>'company_id')::uuid;
begin
  if r->>'vehicle_id' is not null and not exists (select 1 from vehicles where id = (r->>'vehicle_id')::uuid and company_id = co) then
    raise exception '車両が見つかりません' using errcode = '42501';
  end if;
  if r->>'detector_id' is not null and not exists (select 1 from detectors where id = (r->>'detector_id')::uuid and company_id = co) then
    raise exception '検知器が見つかりません' using errcode = '42501';
  end if;
  if r->>'location_id' is not null and not exists (select 1 from locations where id = (r->>'location_id')::uuid and company_id = co) then
    raise exception '現場が見つかりません' using errcode = '42501';
  end if;
  if r->>'drive_id' is not null and not exists (select 1 from drives where id = (r->>'drive_id')::uuid and company_id = co) then
    raise exception '運転の記録が見つかりません' using errcode = '42501';
  end if;
  if r->>'driver_id' is not null and not exists (select 1 from members where user_id = (r->>'driver_id')::uuid and company_id = co) then
    raise exception 'ドライバーが見つかりません' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function fleet_same_company() from public, anon, authenticated;

do $$ declare t text; begin
  foreach t in array array['checks', 'drives', 'stops', 'incidents', 'fuel_logs', 'daily_reports', 'speed_events'] loop
    if to_regclass(t) is not null then
      execute format('drop trigger if exists %I on %I', 'a_' || t || '_same_company', t);
      -- named with a leading "a" so it runs before the other BEFORE triggers on the table
      execute format('create trigger %I before insert or update on %I for each row execute function fleet_same_company()',
                     'a_' || t || '_same_company', t);
    end if;
  end loop;
end $$;

-- ---------- speed events come from the server only ----------
-- The app only reads them; speeding is worked out from drive_points by the database.
drop policy if exists own_insert on speed_events;

-- ---------- drives: the phone only ends its own open (or just-ended) drive ----------
-- The app's only update is ended_at (Outbox). finish_drive and purge_old_locations run as the owner.
revoke update on drives from authenticated, anon;
grant update (ended_at) on drives to authenticated;
drop policy if exists own_update on drives;
create policy own_update on drives for update
  using (driver_id = auth.uid() and (ended_at is null or ended_at > now() - interval '1 day'))
  with check (driver_id = auth.uid());
-- The end time must be a real one. A phone clock a little fast is clamped to now (never refused, so a
-- drive's end is never set aside); a far-future end (over 1 day) or one well before the start is refused,
-- since it would keep the drive open for edits and points. finish_drive's fallback (the last point) is clamped too.
create or replace function drives_end_sane() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.ended_at is distinct from old.ended_at and new.ended_at is not null then
    if new.ended_at > now() + interval '1 day' or new.ended_at < new.started_at - interval '1 hour' then
      raise exception '終了時刻が正しくありません' using errcode = '22007';
    end if;
    new.ended_at := greatest(new.started_at, least(new.ended_at, now()));
  end if;
  return new;
end $$;
drop trigger if exists drives_end_sane on drives;
create trigger drives_end_sane before update of ended_at on drives for each row execute function drives_end_sane();

-- ---------- drive_points ----------
-- The policy checks ownership only. Timing is handled row by row in a trigger that drops a stray point
-- instead of failing: one point with a stale timestamp (a cached first GPS fix) must never make the
-- server refuse a whole batch and lose the drive. Dropped points are counted on the drive.
alter table drives add column if not exists points_dropped int not null default 0;   -- a rough count: a resent batch counts again
drop policy if exists pts_insert on drive_points;
create policy pts_insert on drive_points for insert with check (exists (
  select 1 from drives d where d.id = drive_points.drive_id and d.driver_id = auth.uid()));

create or replace function drive_points_window() returns trigger
language plpgsql security definer set search_path = public as $$
declare d drives;
begin
  if current_setting('fleet.seeding', true) = 'on' then return new; end if;
  select * into d from drives where id = new.drive_id;
  -- Inside the drive's time: 5 minutes before the start, up to 30 minutes after its end or now
  -- (phone clocks run a little fast). A drive that ended over 7 days ago takes no more points.
  if new.t < d.started_at - interval '5 minutes'
     or new.t > coalesce(d.ended_at, now()) + interval '30 minutes'
     or new.t > now() + interval '30 minutes'
     or (d.ended_at is not null and d.ended_at < now() - interval '7 days') then
    update drives set points_dropped = points_dropped + 1 where id = d.id;
    return null;
  end if;
  return new;
end $$;
revoke all on function drive_points_window() from public, anon, authenticated;
drop trigger if exists drive_points_window on drive_points;
create trigger drive_points_window before insert on drive_points for each row execute function drive_points_window();
