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

-- ---------- drive_points: only inside the drive's own time, and not for long-finished drives ----------
-- 3 days of grace so a phone that was offline can still send its Outbox.
drop policy if exists pts_insert on drive_points;
create policy pts_insert on drive_points for insert with check (exists (
  select 1 from drives d where d.id = drive_points.drive_id and d.driver_id = auth.uid()
     and (d.ended_at is null or d.ended_at > now() - interval '3 days')
     and drive_points.t >= d.started_at - interval '5 minutes'
     and drive_points.t <= coalesce(d.ended_at, now()) + interval '5 minutes'));
