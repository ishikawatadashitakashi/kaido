-- Round 23: 乗り換え (switching from another service). Managers bring their vans, and their customers'
-- sites with machines, in from a CSV (from Excel or the old service's export). The browser reads the file,
-- finds each address on the map (国土地理院 address search, free) and sends the rows here.
-- Running the same file again updates rows instead of making copies. Safe to run more than once.

-- Vans: matched by 車両名 within the company.
create or replace function import_vehicles(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); off uuid; x jsonb; vid uuid; n_new int := 0; n_upd int := 0; k int;
        inks text[] := array['#2F6FD6', '#E07A2C', '#2E9A5E', '#3F7F7F', '#0EA5B7', '#D946A6', '#C9A227', '#5B6B7F', '#84A31A', '#9A5B2E', '#E8608A', '#1E3A8A'];
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 500 then raise exception '一度に取り込めるのは500台までです'; end if;
  select office_id into off from members where user_id = auth.uid();
  select count(*) into k from vehicles where company_id = co;
  for x in select e from jsonb_array_elements(p_rows) t(e) loop
    if coalesce(trim(x->>'name'), '') = '' then continue; end if;
    select id into vid from vehicles where company_id = co and name = trim(x->>'name');
    if vid is null then
      insert into vehicles (company_id, office_id, name, plate, model, shaken_due, periodic_inspection_due, insurance_due, ink)
      values (co, off, trim(x->>'name'), nullif(trim(x->>'plate'), ''), nullif(trim(x->>'model'), ''),
              (nullif(x->>'shaken', ''))::date, (nullif(x->>'periodic', ''))::date, (nullif(x->>'insurance', ''))::date,
              inks[(k % 12) + 1]);
      k := k + 1; n_new := n_new + 1;
    else
      -- Only fill what the file has; an empty cell never wipes a date already entered.
      update vehicles set plate = coalesce(nullif(trim(x->>'plate'), ''), plate), model = coalesce(nullif(trim(x->>'model'), ''), model),
             shaken_due = coalesce((nullif(x->>'shaken', ''))::date, shaken_due),
             periodic_inspection_due = coalesce((nullif(x->>'periodic', ''))::date, periodic_inspection_due),
             insurance_due = coalesce((nullif(x->>'insurance', ''))::date, insurance_due)
       where id = vid;
      n_upd := n_upd + 1;
    end if;
    vid := null;
  end loop;
  return jsonb_build_object('new', n_new, 'updated', n_upd);
end $$;
revoke all on function import_vehicles(jsonb) from public, anon;
grant execute on function import_vehicles(jsonb) to authenticated;

-- Sites and machines: one CSV row per machine (or per site without machines). A site is matched by
-- 顧客コード, else by 店名 + 住所. A machine is matched by 製造番号, else by 機器 + 型式 at that site.
create or replace function import_sites(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); off uuid; x jsonb; lid uuid; n_new int := 0; n_upd int := 0; n_eq int := 0;
        seen uuid[] := '{}'; pos geography;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 3000 then raise exception '一度に取り込めるのは3000行までです'; end if;
  select office_id into off from members where user_id = auth.uid();
  for x in select e from jsonb_array_elements(p_rows) t(e) loop
    if coalesce(trim(x->>'name'), '') = '' or x->>'lat' is null or x->>'lng' is null then continue; end if;
    -- Japan only, so a swapped or empty coordinate never lands a site in the sea.
    if (x->>'lat')::float not between 20 and 46 or (x->>'lng')::float not between 122 and 154 then continue; end if;
    pos := st_setsrid(st_makepoint((x->>'lng')::float, (x->>'lat')::float), 4326)::geography;
    lid := null;
    if coalesce(trim(x->>'code'), '') <> '' then
      select id into lid from locations where company_id = co and external_id = trim(x->>'code');
    end if;
    if lid is null then
      select id into lid from locations where company_id = co and name = trim(x->>'name')
         and coalesce(address, '') = coalesce(trim(x->>'address'), '') limit 1;
    end if;
    if lid is null then
      insert into locations (company_id, office_id, name, external_id, position, radius_m, kind, customer, address, phone, open_hours, access_note, inspect_months)
      values (co, off, trim(x->>'name'), nullif(trim(x->>'code'), ''), pos, 80, nullif(trim(x->>'kind'), ''), nullif(trim(x->>'customer'), ''),
              nullif(trim(x->>'address'), ''), nullif(trim(x->>'phone'), ''), nullif(trim(x->>'hours'), ''), nullif(trim(x->>'note'), ''),
              coalesce((nullif(x->>'months', ''))::int, 3))
      returning id into lid;
      n_new := n_new + 1; seen := seen || lid;
    elsif not lid = any(seen) then
      update locations set name = trim(x->>'name'), position = pos,
             external_id = coalesce(nullif(trim(x->>'code'), ''), external_id), kind = coalesce(nullif(trim(x->>'kind'), ''), kind),
             customer = coalesce(nullif(trim(x->>'customer'), ''), customer), address = coalesce(nullif(trim(x->>'address'), ''), address),
             phone = coalesce(nullif(trim(x->>'phone'), ''), phone), open_hours = coalesce(nullif(trim(x->>'hours'), ''), open_hours),
             access_note = coalesce(nullif(trim(x->>'note'), ''), access_note),
             inspect_months = coalesce((nullif(x->>'months', ''))::int, inspect_months)
       where id = lid;
      n_upd := n_upd + 1; seen := seen || lid;
    end if;
    if coalesce(trim(x->>'eq_kind'), '') <> '' and not exists (
         select 1 from equipment e where e.location_id = lid and (
           (coalesce(trim(x->>'serial'), '') <> '' and e.serial = trim(x->>'serial'))
           or (coalesce(trim(x->>'serial'), '') = '' and e.kind = trim(x->>'eq_kind') and coalesce(e.model, '') = coalesce(trim(x->>'model'), '')))) then
      insert into equipment (company_id, location_id, kind, model, serial, installed_on)
      values (co, lid, trim(x->>'eq_kind'), nullif(trim(x->>'model'), ''), nullif(trim(x->>'serial'), ''), (nullif(x->>'installed', ''))::date);
      n_eq := n_eq + 1;
    end if;
  end loop;
  return jsonb_build_object('new', n_new, 'updated', n_upd, 'equipment', n_eq);
end $$;
revoke all on function import_sites(jsonb) from public, anon;
grant execute on function import_sites(jsonb) to authenticated;
