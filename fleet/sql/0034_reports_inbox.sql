-- Cycle 2: 日報 the office still has to look at, whatever day they are from. Safe to run more than once.
-- Until now a report could only be approved by opening its day on 今日, and a report nobody sent showed up nowhere.

-- waiting = sent, not yet confirmed by a manager. missing = the van was driven that day and no report was sent
-- (from the day after, so today's drivers are not listed while still out).
drop function if exists report_inbox(int);
create function report_inbox(p_days int default 14)
returns table (status text, report_id uuid, day date, driver_id uuid, driver text, vehicle_id uuid, vehicle text, ink text,
               out_at timestamptz, back_at timestamptz, distance_m numeric, stop_count int, note text,
               odometer_km numeric, prev_odometer_km numeric, submitted_at timestamptz, active boolean, waiting_total int)
language plpgsql stable security definer set search_path = public as $$
declare co uuid := my_company(); d1 date := (now() at time zone 'Asia/Tokyo')::date;
        d0 date := d1 - least(greatest(coalesce(p_days, 14), 1), 62);
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  return query
  with driven as (
    select d.driver_id, d.vehicle_id, (d.started_at at time zone 'Asia/Tokyo')::date as dday,
           min(d.started_at) as first_at, max(d.ended_at) as last_at, sum(d.distance_m) as dist
      from drives d
     where d.company_id = co and d.started_at >= d0::timestamp at time zone 'Asia/Tokyo'
       and d.started_at < d1::timestamp at time zone 'Asia/Tokyo'
     group by 1, 2, 3 having sum(d.distance_m) >= 500)
  select x.st, x.rid, x.xday, x.did, m.display_name, x.vid, v.name, v.ink, x.o, x.b, x.dist, x.stops, x.nt, x.odo,
         (select p.odometer_end_km from daily_reports p where p.company_id = co and p.vehicle_id = x.vid and p.day < x.xday
             and p.submitted_at is not null and p.odometer_end_km is not null order by p.day desc, p.submitted_at desc limit 1),
         x.sent, m.active is not false and m.user_id is not null, x.total
    from (
      -- Sent reports stay listed until someone confirms them, however old they are: the newest 200 at a time, with the
      -- true number beside them (the API cuts any answer at 1,000 rows, and a company that never confirmed has more).
      (select 'waiting' as st, r.id as rid, r.day as xday, r.driver_id as did, r.vehicle_id as vid, r.out_at as o, r.back_at as b,
             r.distance_m as dist, r.stop_count as stops, r.note as nt, r.odometer_end_km as odo, r.submitted_at as sent,
             (count(*) over ())::int as total
        from daily_reports r where r.company_id = co and r.submitted_at is not null and r.approved_at is null
       order by r.day desc, r.id limit 200)
      union all
      select 'missing', null, w.dday, w.driver_id, w.vehicle_id, w.first_at, w.last_at, w.dist, null, null, null, null, null
        from driven w where not exists (select 1 from daily_reports r where r.company_id = co and r.driver_id = w.driver_id
                                          and r.vehicle_id = w.vehicle_id and r.day = w.dday and r.submitted_at is not null)
    ) x
    join vehicles v on v.id = x.vid
    left join members m on m.user_id = x.did
   order by x.xday desc, van_no(v.name), v.name;
end $$;

-- Several at once. Returns how many were confirmed by this call (one already confirmed is left as it was).
create or replace function approve_reports(p_ids uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if coalesce(array_length(p_ids, 1), 0) > 500 then raise exception '一度に確認できるのは500件までです'; end if;
  update daily_reports set approved_at = now(), approved_by = auth.uid()
   where id = any(p_ids) and company_id = my_company() and submitted_at is not null and approved_at is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- Same as before plus the customer code: 顧客 searches by it, and the edit form refuses one that is already used.
create or replace function site_list()
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'code', l.external_id, 'kind', l.kind, 'customer', l.customer, 'address', l.address,
           'visits', (select count(*) from jobs j where j.location_id = l.id and j.status in ('done', 'parts')),
           'last', (select max(finished_at) from jobs j where j.location_id = l.id),
           'next', coalesce(
              (select min(window_start) from jobs j where j.location_id = l.id and j.kind = 'inspection' and j.status in ('open', 'assigned') and j.window_start > now()),
              coalesce((select max(finished_at) from jobs j where j.location_id = l.id and j.kind = 'inspection' and j.status = 'done'),
                       (select max(finished_at) from jobs j where j.location_id = l.id), l.created_at) + make_interval(months => l.inspect_months)),
           'next_booked', exists (select 1 from jobs j where j.location_id = l.id and j.kind = 'inspection' and j.status in ('open', 'assigned') and j.window_start > now()),
           'repairs_90d', (select count(*) from jobs j where j.location_id = l.id and j.kind in ('repair', 'emergency') and j.created_at > now() - interval '90 days'))
         order by l.name), '[]')
  from locations l where l.company_id = my_company() and l.kind is not null $$;

create index if not exists daily_reports_waiting on daily_reports (company_id, day desc) where submitted_at is not null and approved_at is null;

-- A machine may only stand at a site of its own company (0028 covers the tables the phone writes).
drop trigger if exists a_equipment_same_company on equipment;
create trigger a_equipment_same_company before insert or update on equipment for each row execute function fleet_same_company();

-- 顧客コード names one site: the importer looks sites up by it. Checked when a code is set or changed, so rows that
-- already share one can still be edited.
create or replace function site_code_once() returns trigger
language plpgsql security definer set search_path = public as $$
declare other text;
begin
  new.external_id := nullif(btrim(new.external_id), '');
  if new.external_id is null or (tg_op = 'UPDATE' and new.external_id is not distinct from old.external_id) then return new; end if;
  perform pg_advisory_xact_lock(hashtextextended(new.company_id::text || new.external_id, 0));
  select name into other from locations where company_id = new.company_id and external_id = new.external_id and id <> new.id limit 1;
  if other is not null then raise exception '顧客コード % は「%」で使われています', new.external_id, other; end if;
  return new;
end $$;
revoke all on function site_code_once() from public, anon, authenticated;
drop trigger if exists locations_code_once on locations;
create trigger locations_code_once before insert or update of external_id on locations for each row execute function site_code_once();

revoke all on function report_inbox(int), approve_reports(uuid[]) from public, anon;
grant execute on function report_inbox(int), approve_reports(uuid[]) to authenticated;
