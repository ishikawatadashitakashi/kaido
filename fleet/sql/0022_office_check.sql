-- Round 20 (rev. after review): 事務所の端末 (office tablet).
-- Drivers check at the office's fixed detector on one shared tablet signed in as a manager.
-- * A check is only confirmed (対面) when a manager standing there picks their own name and types their
--   own 4-digit PIN on the tablet. Otherwise it waits on the 点呼 page like any other check.
-- * The tablet stays locked to the check page; leaving it needs a manager PIN.
-- * The time is the server's, the photo must be new and unused, and 体調 must be answered.
-- Also closes an older gap: a check row can no longer arrive with a confirmation already filled in.
-- Needs pgcrypto (Supabase: schema extensions). Safe to run more than once.

-- ---------- Manager PINs (hash only; 5 wrong tries lock that PIN for 15 minutes) ----------
create table if not exists manager_pins (
  user_id uuid primary key references members (user_id) on delete cascade,
  company_id uuid not null references companies on delete cascade,
  pin_hash text not null,
  failed int not null default 0,
  locked_until timestamptz,
  updated_at timestamptz not null default now()
);
alter table manager_pins enable row level security;   -- no policies: only the functions below touch it
revoke all on manager_pins from anon, authenticated;

create or replace function set_my_pin(p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not is_manager() then raise exception '管理者のみ設定できます'; end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then raise exception '暗証番号は数字4桁にしてください'; end if;
  if p_pin in ('0000', '1111', '1234', '2222', '9999', '4321') then raise exception '推測されやすい番号は使えません'; end if;
  insert into manager_pins (user_id, company_id, pin_hash) values (auth.uid(), my_company(), crypt(p_pin, gen_salt('bf')))
  on conflict (user_id) do update set pin_hash = excluded.pin_hash, failed = 0, locked_until = null, updated_at = now();
end $$;
revoke all on function set_my_pin(text) from public, anon;
grant execute on function set_my_pin(text) to authenticated;

create or replace function my_pin_set() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from manager_pins where user_id = auth.uid());
$$;
revoke all on function my_pin_set() from public, anon;
grant execute on function my_pin_set() to authenticated;

-- Internal: checks a PIN and counts wrong tries. Not callable from the app.
create or replace function pin_ok(p_user uuid, p_pin text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare r manager_pins;
begin
  select * into r from manager_pins where user_id = p_user and company_id = my_company();
  if r.user_id is null or (r.locked_until is not null and r.locked_until > now()) then return false; end if;
  if r.pin_hash = crypt(coalesce(p_pin, ''), r.pin_hash) then
    update manager_pins set failed = 0, locked_until = null where user_id = p_user;
    return true;
  end if;
  update manager_pins set failed = r.failed + 1,
         locked_until = case when r.failed + 1 >= 5 then now() + interval '15 minutes' end
   where user_id = p_user;
  return false;
end $$;
revoke all on function pin_ok(uuid, text) from public, anon, authenticated;

-- Managers who can confirm on the tablet (they have set a PIN). Manager session only.
create or replace function office_confirmers() returns table (user_id uuid, name text, role text)
language sql stable security definer set search_path = public as $$
  select m.user_id, m.display_name, confirmer_role(m.user_id, (now() at time zone 'Asia/Tokyo')::date)
    from members m join manager_pins p on p.user_id = m.user_id
   where m.company_id = my_company() and is_manager() and m.role in ('manager', 'admin') and coalesce(m.active, true)
   order by m.display_name;
$$;
revoke all on function office_confirmers() from public, anon;
grant execute on function office_confirmers() to authenticated;

-- Leaving the locked check page: any manager's own PIN.
create or replace function office_unlock(p_user uuid, p_pin text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then return false; end if;
  return pin_ok(p_user, p_pin);
end $$;
revoke all on function office_unlock(uuid, text) from public, anon;
grant execute on function office_unlock(uuid, text) to authenticated;

-- ---------- A check row never arrives already confirmed ----------
-- Before this, a phone could insert a check with confirmed_by filled in. Confirmation only comes from
-- the functions that set fleet.confirming (confirm_check, confirm_checks, office_check).
create or replace function checks_no_self_confirm() returns trigger
language plpgsql as $$
begin
  if current_setting('fleet.confirming', true) is distinct from 'on' and current_setting('fleet.seeding', true) is distinct from 'on' then
    new.confirmed_at := null; new.confirmed_by := null; new.confirmed_role := null; new.confirmed_name := null;
    new.confirm_method := null; new.instruction := null;
  end if;
  return new;
end $$;
drop trigger if exists checks_no_self_confirm on checks;
create trigger checks_no_self_confirm before insert on checks for each row execute function checks_no_self_confirm();

-- A photo is evidence for one check only.
do $$ begin
  if not exists (select 1 from checks where face_photo_path is not null group by face_photo_path having count(*) > 1) then
    create unique index if not exists checks_photo_once on checks (face_photo_path) where face_photo_path is not null;
  end if;  -- sample data with a shared placeholder photo: office_check still refuses a used path itself
end $$;

-- ---------- The check itself ----------
drop function if exists office_check(uuid, uuid, check_kind, numeric, uuid, text, boolean, jsonb, timestamptz);
create or replace function office_check(p_driver uuid, p_vehicle uuid, p_kind check_kind, p_mg numeric,
  p_detector uuid, p_photo_path text, p_feeling_ok boolean, p_inspection jsonb default '{}',
  p_confirm_by uuid default null, p_pin text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); id uuid; clean boolean; insp_ok boolean; conf boolean := false;
        cname text; crole text;
begin
  if not is_manager() then raise exception '管理者のアカウントでログインした端末でのみ使えます'; end if;
  if not exists (select 1 from members where user_id = p_driver and company_id = co and coalesce(active, true)) then raise exception 'ドライバーが見つかりません'; end if;
  if not exists (select 1 from vehicles where vehicles.id = p_vehicle and company_id = co) then raise exception '車両が見つかりません'; end if;
  if not exists (select 1 from detectors where detectors.id = p_detector and company_id = co and retired_on is null) then raise exception '検知器を選んでください'; end if;
  if p_feeling_ok is null then raise exception '体調を選んでください'; end if;
  if p_mg is null or p_mg < 0 or p_mg > 2 then raise exception '検知器の数値を確認してください'; end if;
  -- The photo: in this company's checks folder, uploaded in the last 15 minutes, never used before.
  if p_photo_path is null or left(p_photo_path, length(co::text) + 8) <> co::text || '/checks/'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'fleet-photos' and o.name = p_photo_path and o.created_at > now() - interval '15 minutes')
     or exists (select 1 from checks c where c.face_photo_path = p_photo_path) then
    raise exception '写真を撮影してください';
  end if;
  -- The manager who confirms face to face: their own name and PIN, never the driver.
  if p_confirm_by is not null then
    if p_confirm_by = p_driver then raise exception '自分のチェックは確認できません'; end if;
    if not exists (select 1 from members where user_id = p_confirm_by and company_id = co and role in ('manager', 'admin') and coalesce(active, true)) then
      raise exception '確認する管理者が見つかりません';
    end if;
    if not pin_ok(p_confirm_by, p_pin) then
      -- Nothing is saved; the wrong try is counted (no exception, so the count is kept).
      return jsonb_build_object('saved', false, 'pin', false);
    end if;
  end if;

  insp_ok := p_kind = 'post' or not exists (select 1 from jsonb_each_text(coalesce(p_inspection, '{}')) e where e.key <> 'note' and e.value = 'ng');
  clean := p_mg = 0 and p_feeling_ok and insp_ok;
  conf := clean and p_confirm_by is not null;
  if conf then
    select display_name into cname from members where user_id = p_confirm_by;
    crole := confirmer_role(p_confirm_by, (now() at time zone 'Asia/Tokyo')::date);
    perform set_config('fleet.confirming', 'on', true);
  end if;
  insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, method, alcohol_mg_per_l, face_photo_path,
                      feeling_ok, inspection, inspection_ok, detector_id,
                      confirmed_by, confirmed_at, confirmed_role, confirmed_name, confirm_method)
  values (co, p_vehicle, p_driver, p_kind, now(), 'in_person', round(p_mg, 2), p_photo_path,
          p_feeling_ok, case when p_kind = 'pre' then coalesce(p_inspection, '{}') else '{}' end, insp_ok, p_detector,
          case when conf then p_confirm_by end, case when conf then now() end, case when conf then crole end,
          case when conf then cname end, case when conf then 'in_person'::check_method end)
  returning checks.id into id;
  if conf then perform set_config('fleet.confirming', 'off', true); end if;
  return jsonb_build_object('saved', true, 'id', id, 'clean', clean, 'confirmed', conf);
end $$;
revoke all on function office_check(uuid, uuid, check_kind, numeric, uuid, text, boolean, jsonb, uuid, text) from public, anon;
grant execute on function office_check(uuid, uuid, check_kind, numeric, uuid, text, boolean, jsonb, uuid, text) to authenticated;
