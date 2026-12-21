-- Round 23: 乗り換え (switching from another service). Managers bring their vans, and their customers'
-- sites with machines, in from a CSV (from Excel or the old service's export). The browser reads the file,
-- finds each address on the map (国土地理院 address search, free) and sends the rows here.
-- Running the same file again updates rows instead of making copies. The page sends 250 rows per call.
-- Text is cut to: name 100, plate 20, model/serial/code 50, address 200, note 500. Safe to run more than once.

-- Vans: matched by 車両名 within the company.
create or replace function import_vehicles(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); off uuid; x jsonb; vid uuid; n_new int := 0; n_upd int := 0; k int; skipped jsonb := '[]';
        inks text[] := array['#2F6FD6', '#E07A2C', '#2E9A5E', '#3F7F7F', '#0EA5B7', '#D946A6', '#C9A227', '#5B6B7F', '#84A31A', '#9A5B2E', '#E8608A', '#1E3A8A'];
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 500 then raise exception '一度に取り込めるのは500台までです'; end if;
  select office_id into off from members where user_id = auth.uid();
  select count(*) into k from vehicles where company_id = co;
  for x in select e from jsonb_array_elements(p_rows) t(e) loop
    if coalesce(trim(x->>'name'), '') = '' then continue; end if;
    begin  -- one bad cell (an impossible date, say) skips that row only
    select id into vid from vehicles where company_id = co and name = left(trim(x->>'name'), 100);
    if vid is null then
      insert into vehicles (company_id, office_id, name, plate, model, shaken_due, periodic_inspection_due, insurance_due, ink)
      values (co, off, left(trim(x->>'name'), 100), nullif(left(trim(x->>'plate'), 20), ''), nullif(left(trim(x->>'model'), 50), ''),
              (nullif(x->>'shaken', ''))::date, (nullif(x->>'periodic', ''))::date, (nullif(x->>'insurance', ''))::date,
              inks[(k % 12) + 1]);
      k := k + 1; n_new := n_new + 1;
    else
      -- Only fill what the file has; an empty cell never wipes a date already entered.
      update vehicles set plate = coalesce(nullif(left(trim(x->>'plate'), 20), ''), plate), model = coalesce(nullif(left(trim(x->>'model'), 50), ''), model),
             shaken_due = coalesce((nullif(x->>'shaken', ''))::date, shaken_due),
             periodic_inspection_due = coalesce((nullif(x->>'periodic', ''))::date, periodic_inspection_due),
             insurance_due = coalesce((nullif(x->>'insurance', ''))::date, insurance_due)
       where id = vid;
      n_upd := n_upd + 1;
    end if;
    exception when others then
      skipped := skipped || jsonb_build_object('row', x->'row', 'reason', case when sqlstate like '22%' then '日付や数値が読めません' else '保存できません' end);
    end;
    vid := null;
  end loop;
  return jsonb_build_object('new', n_new, 'updated', n_upd, 'skipped', skipped);
end $$;
revoke all on function import_vehicles(jsonb) from public, anon;
grant execute on function import_vehicles(jsonb) to authenticated;

-- Sites and machines: one CSV row per machine (or per site without machines). A site is matched by
-- 顧客コード, else by 店名 + 住所. A machine is matched by 製造番号, else by 機器 + 型式 at that site.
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
      values (co, off, left(trim(x->>'name'), 100), nullif(left(trim(x->>'code'), 50), ''), pos, 80, nullif(left(trim(x->>'kind'), 30), ''), nullif(left(trim(x->>'customer'), 100), ''),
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
