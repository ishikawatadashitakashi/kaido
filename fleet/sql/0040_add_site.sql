-- 0040: add one customer by hand. import_sites updates a site whose code or name and address already exist, which is
-- right for a CSV and wrong here: it could overwrite a customer a colleague added a minute ago. This only ever adds.
create or replace function add_site(p jsonb) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare co uuid := my_company(); nm text := left(trim(coalesce(p->>'name', '')), 100); cd text := nullif(left(trim(coalesce(p->>'code', '')), 50), '');
        ad text := nullif(left(trim(coalesce(p->>'address', '')), 200), ''); lat float := (p->>'lat')::float; lng float := (p->>'lng')::float; other text; id uuid;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if nm = '' then raise exception '現場名を入力してください'; end if;
  if lat is null or lng is null or lat not between 20 and 46 or lng not between 122 and 154 then raise exception '住所の位置が見つかりませんでした'; end if;
  perform pg_advisory_xact_lock(hashtextextended('site' || co::text, 0));   -- a double press waits here and is then refused
  if cd is not null then
    select l.name into other from locations l where l.company_id = co and l.external_id = cd limit 1;
    if found then raise exception '顧客コード % は「%」で使われています', cd, other; end if;
  end if;
  if exists (select 1 from locations l where l.company_id = co and l.kind is not null and l.name = nm and coalesce(l.address, '') = coalesce(ad, '')) then
    raise exception '同じ名前と住所の顧客が、もう登録されています'; end if;
  insert into locations (company_id, office_id, name, external_id, position, radius_m, kind, customer, address, phone, open_hours, access_note, inspect_months)
  values (co, (select office_id from members where user_id = auth.uid()), nm, cd, st_setsrid(st_makepoint(lng, lat), 4326)::geography, 80,
          coalesce(nullif(left(trim(p->>'kind'), 30), ''), 'その他'), nullif(left(trim(p->>'customer'), 100), ''), ad, nullif(left(trim(p->>'phone'), 30), ''),
          nullif(left(trim(p->>'hours'), 100), ''), nullif(left(trim(p->>'note'), 500), ''), least(24, greatest(1, coalesce((nullif(p->>'months', ''))::int, 3))))
  returning locations.id into id;
  return id;
end $$;
revoke all on function add_site(jsonb) from public, anon;
grant execute on function add_site(jsonb) to authenticated;
