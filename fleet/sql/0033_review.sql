-- December 23 review fixes. Safe to run more than once.

-- ---------- 日報: the driver could never submit it ----------
-- own_update (0001) had no "with check", so Postgres also asked the new row for submitted_at is null and
-- refused every submit. The driver may now set only these four columns, once: the figures come from
-- build_daily_report and the approval from approve_report (both run as the owner).
revoke insert, update on daily_reports from authenticated, anon;
grant insert (company_id, vehicle_id, driver_id, day) on daily_reports to authenticated;
grant update (note, odometer_end_km, odometer_photo_path, submitted_at) on daily_reports to authenticated;
drop policy if exists own_update on daily_reports;
create policy own_update on daily_reports for update
  using (driver_id = auth.uid() and company_id = my_company() and submitted_at is null)
  with check (driver_id = auth.uid() and company_id = my_company());

-- ---------- Sample-company tools: not for signed-in users ----------
-- Any manager could call these on a real company; fleet_demo2_end marks old alerts (alcohol too) as resolved.
-- To refill the sales sample, grant them again for that moment, then run this block again.
do $$ declare f text; begin
  foreach f in array array['fleet_demo2_clear()', 'fleet_demo2_begin(jsonb)', 'fleet_demo2_day(jsonb, jsonb)', 'fleet_demo2_end()',
                           'fleet_demo3_sites(jsonb, jsonb)', 'fleet_demo3_jobs(jsonb, jsonb)'] loop
    if to_regprocedure(f) is not null then execute format('revoke execute on function %s from public, anon, authenticated', f); end if;
  end loop;
end $$;

-- ---------- CSV import: a site without 業種 was saved but never listed ----------
-- site_list shows only places with a kind (depots and parking spots have none). Same function as 0024, except
-- that a new site without 業種 gets その他.
create or replace function import_sites(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); off uuid; x jsonb; lid uuid; n_new int := 0; n_upd int := 0; n_eq int := 0;
        seen uuid[] := '{}'; pos geography; skipped jsonb := '[]'; lat float; lng float; st text; eq int;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 3000 then raise exception '一度に取り込めるのは3000行までです'; end if;
  select office_id into off from members where user_id = auth.uid();
  for x in select e from jsonb_array_elements(p_rows) t(e) loop
    if coalesce(trim(x->>'name'), '') = '' then continue; end if;
    begin  -- one bad cell skips that row only, with the reason, instead of stopping the whole file
    lat := (x->>'lat')::float; lng := (x->>'lng')::float;
    -- Japan only, so a swapped or empty coordinate never lands a site in the sea.
    if lat is null or lng is null or lat not between 20 and 46 or lng not between 122 and 154 then
      skipped := skipped || jsonb_build_object('row', x->'row', 'reason', '位置が日本の外か空です');
      continue;
    end if;
    pos := st_setsrid(st_makepoint(lng, lat), 4326)::geography;
    lid := null; st := null; eq := 0;
    if coalesce(trim(x->>'code'), '') <> '' then
      select id into lid from locations where company_id = co and external_id = left(trim(x->>'code'), 50);
    end if;
    if lid is null then
      select id into lid from locations where company_id = co and name = left(trim(x->>'name'), 100)
         and coalesce(address, '') = coalesce(left(trim(x->>'address'), 200), '') limit 1;
    end if;
    if lid is null then
      insert into locations (company_id, office_id, name, external_id, position, radius_m, kind, customer, address, phone, open_hours, access_note, inspect_months)
      values (co, off, left(trim(x->>'name'), 100), nullif(left(trim(x->>'code'), 50), ''), pos, 80, coalesce(nullif(left(trim(x->>'kind'), 30), ''), 'その他'), nullif(left(trim(x->>'customer'), 100), ''),
              nullif(left(trim(x->>'address'), 200), ''), nullif(left(trim(x->>'phone'), 30), ''), nullif(left(trim(x->>'hours'), 100), ''), nullif(left(trim(x->>'note'), 500), ''),
              least(24, greatest(1, coalesce((nullif(x->>'months', ''))::int, 3))))
      returning id into lid;
      st := 'new';
    elsif not lid = any(seen) then
      update locations set name = left(trim(x->>'name'), 100), position = pos,
             external_id = coalesce(nullif(left(trim(x->>'code'), 50), ''), external_id), kind = coalesce(nullif(left(trim(x->>'kind'), 30), ''), kind),
             customer = coalesce(nullif(left(trim(x->>'customer'), 100), ''), customer), address = coalesce(nullif(left(trim(x->>'address'), 200), ''), address),
             phone = coalesce(nullif(left(trim(x->>'phone'), 30), ''), phone), open_hours = coalesce(nullif(left(trim(x->>'hours'), 100), ''), open_hours),
             access_note = coalesce(nullif(left(trim(x->>'note'), 500), ''), access_note),
             inspect_months = least(24, greatest(1, coalesce((nullif(x->>'months', ''))::int, inspect_months)))
       where id = lid;
      st := 'upd';
    end if;
    if coalesce(trim(x->>'eq_kind'), '') <> '' and not exists (
         select 1 from equipment e where e.location_id = lid and (
           (coalesce(trim(x->>'serial'), '') <> '' and e.serial = left(trim(x->>'serial'), 50))
           or (coalesce(trim(x->>'serial'), '') = '' and e.kind = left(trim(x->>'eq_kind'), 50) and coalesce(e.model, '') = coalesce(left(trim(x->>'model'), 50), '')))) then
      insert into equipment (company_id, location_id, kind, model, serial, installed_on)
      values (co, lid, left(trim(x->>'eq_kind'), 50), nullif(left(trim(x->>'model'), 50), ''), nullif(left(trim(x->>'serial'), 50), ''), (nullif(x->>'installed', ''))::date);
      eq := 1;
    end if;
    -- Counted only once the whole row is saved (a failed row's changes are rolled back, these would not be).
    if st is not null then seen := seen || lid; end if;
    n_new := n_new + coalesce((st = 'new')::int, 0); n_upd := n_upd + coalesce((st = 'upd')::int, 0); n_eq := n_eq + eq;
    exception when others then
      skipped := skipped || jsonb_build_object('row', x->'row', 'reason', case when sqlstate like '22%' then '日付や数値が読めません' else '保存できません' end);
    end;
  end loop;
  return jsonb_build_object('new', n_new, 'updated', n_upd, 'equipment', n_eq, 'skipped', skipped);
end $$;
revoke all on function import_sites(jsonb) from public, anon;
grant execute on function import_sites(jsonb) to authenticated;
-- Sites already imported that way: a depot or parking spot has no address, customer or equipment.
update locations l set kind = 'その他'
where l.kind is null and (l.address is not null or l.customer is not null or exists (select 1 from equipment e where e.location_id = l.id));

-- ---------- Vans: 使用終了 (sold or returned) ----------
-- The van's records stay. Drivers no longer see it to pick (managers still do, through co_write), it raises
-- no more 車検/点検/保険 alerts, and the dashboard hides it.
alter table vehicles add column if not exists retired_on date;
drop policy if exists co_read on vehicles;
create policy co_read on vehicles for select using (company_id = my_company() and retired_on is null);
create or replace function raise_due_date_alerts() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into alerts (company_id, kind, vehicle_id, title, body)
  select v.company_id, 'due_date', v.id, format('%s %sまで%s日', v.name, x.label, x.due - current_date), to_char(x.due, 'FMMM月FMDD日') || 'まで'
  from vehicles v
  cross join lateral (values ('車検', 'Shaken', v.shaken_due), ('定期点検', '12-month inspection', v.periodic_inspection_due), ('保険', 'Insurance', v.insurance_due)) x(label, label_en, due)
  where v.retired_on is null and x.due is not null and x.due - current_date in (30, 14, 7, 1)
    and not exists (select 1 from alerts a where a.vehicle_id = v.id and a.kind = 'due_date' and a.created_at::date = current_date and a.title like '%' || x.label || '%');
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function raise_due_date_alerts() from public, anon, authenticated;

-- Same as 0009, without the vans whose use ended by that day.
create or replace function day_board(p_day date)
returns table (vehicle_id uuid, vehicle text, plate text, ink text, locked_reason text,
               driver_id uuid, driver text, pre_at timestamptz, pre_alcohol numeric, inspection_ok boolean,
               post_at timestamptz, post_alcohol numeric, distance_m_today numeric, rest boolean,
               report_id uuid, stop_count int, out_at timestamptz, back_at timestamptz,
               submitted_at timestamptz, approved_at timestamptz, note text, holiday text, holiday_work boolean)
language sql stable security invoker set search_path = public as $$
  select v.id, v.name, v.plate, v.ink, v.locked_reason,
         pre.driver_id, m.display_name,
         pre.checked_at, pre.alcohol_mg_per_l, pre.inspection_ok,
         post.checked_at, post.alcohol_mg_per_l,
         (select coalesce(sum(distance_m),0) from drives d where d.vehicle_id = v.id
            and (d.started_at at time zone 'Asia/Tokyo')::date = p_day),
         pre.checked_at is null and (extract(dow from p_day)::smallint = any(v.rest_days) or h.name is not null),
         r.id, r.stop_count, r.out_at, r.back_at, r.submitted_at, r.approved_at, r.note,
         h.name,
         pre.checked_at is not null and (extract(dow from p_day)::smallint = any(v.rest_days) or h.name is not null)
  from vehicles v
  left join company_holidays h on h.company_id = v.company_id and h.day = p_day
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'pre'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) pre on true
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'post'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) post on true
  left join lateral (select * from daily_reports dr where dr.vehicle_id = v.id and dr.day = p_day
    order by submitted_at desc nulls last limit 1) r on true
  left join members m on m.user_id = pre.driver_id
  where v.retired_on is null or v.retired_on > p_day
  order by van_no(v.name), v.name
$$;
revoke all on function day_board(date) from public, anon;
grant execute on function day_board(date) to authenticated;
