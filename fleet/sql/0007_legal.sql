-- Kaidō Fleet 0007: what the alcohol-check rules ask of the 安全運転管理者 (Road Traffic Act enforcement
-- rules art. 9-10): every check confirmed by the manager (or deputy, or a named helper), a register of
-- managers and detectors, records that can't be changed or deleted (corrections are added as 訂正 rows),
-- a monthly record book, and missing post-drive checks. Safe to run more than once.

-- ---------- 安全運転管理者 register ----------
create table if not exists safety_managers (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  user_id uuid references members (user_id),
  name text not null,                         -- kept even if the person leaves
  role text not null check (role in ('manager', 'deputy')),  -- 安全運転管理者 / 副安全運転管理者
  appointed_on date not null,
  notified_on date,                           -- 公安委員会への届出日 (within 15 days)
  ended_on date,
  created_at timestamptz not null default now()
);
create index if not exists safety_managers_co on safety_managers (company_id);
alter table safety_managers enable row level security;
drop policy if exists co_read on safety_managers;
drop policy if exists co_write on safety_managers;
create policy co_read on safety_managers for select using (company_id = my_company());
create policy co_write on safety_managers for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());

-- ---------- Detector register ----------
create table if not exists detectors (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  name text not null,                         -- 事務所用1 / 4号車 携帯
  model text,
  serial text,
  bought_on date,
  checked_on date,                            -- last 点検 (it reacts to alcohol, it powers on, no damage)
  sensor_due date,                            -- maker's sensor replacement / calibration date
  max_uses int,                               -- maker's use limit, if any
  retired_on date,
  created_at timestamptz not null default now()
);
create index if not exists detectors_co on detectors (company_id);
alter table detectors enable row level security;
drop policy if exists co_read on detectors;
drop policy if exists co_write on detectors;
create policy co_read on detectors for select using (company_id = my_company());
create policy co_write on detectors for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());

-- ---------- Checks: who confirmed, in what capacity, with which detector ----------
alter table checks add column if not exists detector_id uuid references detectors on delete set null;
alter table checks add column if not exists confirmed_role text;      -- 安全運転管理者 / 副安全運転管理者 / 補助者
alter table checks add column if not exists confirmed_name text;      -- kept as written on the day
alter table checks add column if not exists confirm_method check_method;  -- how the manager saw the driver

-- Checks done offline reach the server later with the time the driver did them. That time can't be in the
-- future or more than 36 hours back, and a late arrival is marked (後送信) in the record book.
alter table checks add column if not exists sent_late boolean generated always as (created_at - checked_at > interval '5 minutes') stored;
create or replace function checks_time_guard() returns trigger
language plpgsql as $$
begin
  if new.checked_at > now() + interval '2 minutes' then new.checked_at := now(); end if;
  if new.checked_at < now() - interval '36 hours' and current_setting('fleet.seeding', true) is distinct from 'on' then
    raise exception '36時間より前のチェックは登録できません。管理者に連絡してください';
  end if;
  return new;
end $$;
drop trigger if exists checks_time_guard on checks;
create trigger checks_time_guard before insert on checks for each row execute function checks_time_guard();

-- Uses per detector, for the max_uses limit
create or replace function detector_uses(p_detector uuid) returns int
language sql stable security invoker set search_path = public as $$
  select count(*)::int from checks where detector_id = p_detector
$$;

-- The confirmer's capacity on a given day, from the register; anyone else confirming is a 補助者.
create or replace function confirmer_role(p_user uuid, p_day date) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select case role when 'manager' then '安全運転管理者' else '副安全運転管理者' end
                   from safety_managers
                   where user_id = p_user and company_id = (select company_id from members where user_id = p_user)
                     and appointed_on <= p_day and (ended_on is null or ended_on >= p_day)
                   order by role = 'manager' desc limit 1), '補助者')
$$;

-- Confirm one check (replaces 0001's): records who, in what capacity, how, and the instruction.
create or replace function confirm_check(check_id uuid, instruction_text text, unlock boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare ch checks;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into ch from checks where id = check_id and company_id = my_company();
  if ch.id is null then raise exception '見つかりません'; end if;
  perform set_config('fleet.confirming', 'on', true);
  update checks set confirmed_by = auth.uid(), confirmed_at = now(), instruction = nullif(instruction_text, ''),
         confirmed_role = confirmer_role(auth.uid(), (now() at time zone 'Asia/Tokyo')::date),
         confirmed_name = (select display_name from members where user_id = auth.uid()),
         confirm_method = coalesce(confirm_method, ch.method)
  where id = check_id;
  update alerts set resolved_at = now(), resolved_by = auth.uid() where ref_id = check_id and resolved_at is null;
  if unlock then update vehicles set locked_reason = null, locked_at = null where id = ch.vehicle_id; end if;
end $$;

-- The confirmation queue: checks nobody has confirmed yet, oldest first. flagged = needs a look one by one.
create or replace function pending_checks(p_from date, p_to date)
returns table (id uuid, checked_at timestamptz, kind check_kind, driver text, vehicle text, ink text,
               method check_method, alcohol_mg_per_l numeric, feeling_ok boolean, inspection_ok boolean,
               note text, flagged boolean)
language sql stable security invoker set search_path = public as $$
  select c.id, c.checked_at, c.kind, d.display_name, v.name, v.ink, c.method, c.alcohol_mg_per_l,
         c.feeling_ok, c.inspection_ok, c.inspection->>'note',
         c.alcohol_mg_per_l > 0 or not c.feeling_ok or not c.inspection_ok
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.confirmed_at is null and (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
  order by c.checked_at
$$;

-- Confirm many clean checks at once (0.00 mg/L, feeling and inspection fine). Flagged ones are skipped.
create or replace function confirm_checks(ids uuid[], p_method check_method default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int; nm text; rl text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select display_name into nm from members where user_id = auth.uid();
  rl := confirmer_role(auth.uid(), (now() at time zone 'Asia/Tokyo')::date);
  perform set_config('fleet.confirming', 'on', true);
  update checks c set confirmed_by = auth.uid(), confirmed_at = now(), confirmed_role = rl, confirmed_name = nm,
         confirm_method = coalesce(p_method, c.method)
  where c.id = any(ids) and c.company_id = my_company() and c.confirmed_at is null
    and c.alcohol_mg_per_l = 0 and c.feeling_ok and c.inspection_ok;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------- Records can't be changed: corrections are added beside them ----------
create table if not exists check_corrections (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  check_id uuid not null references checks,
  field text not null check (field in ('alcohol_mg_per_l', 'method', 'vehicle', 'kind', 'instruction', 'note')),
  old_value text,
  new_value text not null,
  reason text not null,
  corrected_by uuid not null references members (user_id),
  corrected_name text not null,
  corrected_at timestamptz not null default now()
);
create index if not exists check_corrections_check on check_corrections (check_id);
alter table check_corrections enable row level security;
drop policy if exists co_read on check_corrections;
create policy co_read on check_corrections for select using (company_id = my_company() and is_manager());
revoke insert, update, delete on check_corrections from anon, authenticated;

create or replace function correct_check(p_check uuid, p_field text, p_value text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare ch checks; old text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception '訂正の理由を入力してください'; end if;
  select * into ch from checks where id = p_check and company_id = my_company();
  if ch.id is null then raise exception '見つかりません'; end if;
  old := case p_field when 'alcohol_mg_per_l' then ch.alcohol_mg_per_l::text when 'method' then ch.method::text
           when 'vehicle' then (select name from vehicles where id = ch.vehicle_id) when 'kind' then ch.kind::text
           when 'instruction' then ch.instruction when 'note' then ch.inspection->>'note' end;
  insert into check_corrections (company_id, check_id, field, old_value, new_value, reason, corrected_by, corrected_name)
  values (ch.company_id, p_check, p_field, old, p_value, p_reason, auth.uid(), (select display_name from members where user_id = auth.uid()));
end $$;

-- The legal fields of a check never change after it is written; only the confirmation is filled in once.
create or replace function checks_frozen() returns trigger
language plpgsql as $$
begin
  if (new.company_id, new.vehicle_id, new.driver_id, new.kind, new.checked_at, new.method, new.alcohol_mg_per_l,
      new.feeling_ok, new.inspection, new.inspection_ok, new.detector_id, new.face_photo_path)
     is distinct from
     (old.company_id, old.vehicle_id, old.driver_id, old.kind, old.checked_at, old.method, old.alcohol_mg_per_l,
      old.feeling_ok, old.inspection, old.inspection_ok, old.detector_id, old.face_photo_path) then
    raise exception '記録は変更できません。訂正として追加してください';
  end if;
  if old.confirmed_at is not null and (new.confirmed_at, new.confirmed_by, new.instruction) is distinct from (old.confirmed_at, old.confirmed_by, old.instruction) then
    raise exception '確認済みの記録は変更できません。訂正として追加してください';
  end if;
  if current_setting('fleet.confirming', true) is distinct from 'on' and new.confirmed_at is distinct from old.confirmed_at then
    raise exception '確認は管理画面から行ってください';
  end if;
  return new;
end $$;
drop trigger if exists checks_frozen on checks;
create trigger checks_frozen before update on checks for each row execute function checks_frozen();
revoke delete on checks from anon, authenticated;
revoke update on checks from anon;

-- ---------- 酒気帯び確認記録簿 (monthly record book) ----------
drop function if exists record_book(date);
create or replace function record_book(p_month date)
returns table (id uuid, checked_at timestamptz, kind check_kind, driver text, vehicle text, plate text,
               method check_method, detector text, alcohol_mg_per_l numeric, feeling_ok boolean, inspection_ok boolean,
               confirmed_name text, confirmed_role text, confirm_method check_method, confirmed_at timestamptz,
               instruction text, sent_late boolean, corrections json)
language sql stable security invoker set search_path = public as $$
  select c.id, c.checked_at, c.kind, d.display_name, v.name, v.plate, c.method,
         coalesce(t.name || coalesce('（' || t.serial || '）', ''), c.detector_model),
         c.alcohol_mg_per_l, c.feeling_ok, c.inspection_ok,
         c.confirmed_name, c.confirmed_role, c.confirm_method, c.confirmed_at, c.instruction, c.sent_late,
         (select json_agg(json_build_object('field', k.field, 'old', k.old_value, 'new', k.new_value, 'reason', k.reason,
                                            'by', k.corrected_name, 'at', k.corrected_at) order by k.corrected_at)
          from check_corrections k where k.check_id = c.id)
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  left join detectors t on t.id = c.detector_id
  where c.checked_at >= (date_trunc('month', p_month) at time zone 'Asia/Tokyo')
    and c.checked_at < ((date_trunc('month', p_month) + interval '1 month') at time zone 'Asia/Tokyo')
  order by c.checked_at
$$;

-- ---------- Missing post-drive checks (乗車後未実施) ----------
-- A pre-drive check with no post-drive check by the same driver and van by 22:00 that day.
create or replace function missing_post_checks(p_from date, p_to date)
returns table (check_id uuid, day date, driver_id uuid, driver text, vehicle_id uuid, vehicle text, pre_at timestamptz)
language sql stable security invoker set search_path = public as $$
  select c.id, (c.checked_at at time zone 'Asia/Tokyo')::date, c.driver_id, d.display_name, c.vehicle_id, v.name, c.checked_at
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.kind = 'pre' and (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    and c.alcohol_mg_per_l = 0
    and now() > (((c.checked_at at time zone 'Asia/Tokyo')::date + time '22:00') at time zone 'Asia/Tokyo')
    and not exists (select 1 from checks p where p.kind = 'post' and p.driver_id = c.driver_id and p.vehicle_id = c.vehicle_id
                    and p.checked_at > c.checked_at
                    and (p.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
  order by c.checked_at desc
$$;

-- Turns missing post checks into alerts once (the dashboard calls this when it opens; pg_cron can too).
create or replace function raise_missing_post_alerts() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
  select c.company_id, 'missing_check', c.vehicle_id, c.driver_id, c.id,
         format('%s %s 乗車後の確認なし', v.name, d.display_name),
         to_char(c.checked_at at time zone 'Asia/Tokyo', 'FMMM月FMDD日') || 'の乗車後チェックがありません'
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.kind = 'pre' and c.checked_at > now() - interval '7 days'
    and c.alcohol_mg_per_l = 0
    and (auth.uid() is null or c.company_id = my_company())
    and now() > (((c.checked_at at time zone 'Asia/Tokyo')::date + time '22:00') at time zone 'Asia/Tokyo')
    and not exists (select 1 from checks p where p.kind = 'post' and p.driver_id = c.driver_id and p.vehicle_id = c.vehicle_id
                    and p.checked_at > c.checked_at
                    and (p.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
    and not exists (select 1 from alerts a where a.ref_id = c.id and a.kind = 'missing_check');
  get diagnostics n = row_count;
  return n;
end $$;

-- Detector and register reminders, for the dashboard's 期限 list.
create or replace function compliance_due() returns table (kind text, name text, due date, note text)
language sql stable security invoker set search_path = public as $$
  select '検知器', t.name, t.sensor_due, 'センサー交換・校正' from detectors t
   where t.retired_on is null and t.sensor_due is not null and t.sensor_due <= current_date + 60
  union all
  select '検知器', t.name, t.checked_on + 7, '定期点検（1週間ごと）' from detectors t
   where t.retired_on is null and (t.checked_on is null or t.checked_on < current_date - 7)
  union all
  select '検知器', t.name, null, format('使用回数 %s / %s', detector_uses(t.id), t.max_uses) from detectors t
   where t.retired_on is null and t.max_uses is not null and detector_uses(t.id) >= t.max_uses * 0.9
  union all
  select '届出', s.name, s.appointed_on + 15, '選任の届出（15日以内）' from safety_managers s
   where s.notified_on is null and s.ended_on is null
  order by 3 nulls first
$$;

grant select, insert, update on safety_managers, detectors to authenticated;
grant select on check_corrections to authenticated;
grant execute on all functions in schema public to authenticated;
