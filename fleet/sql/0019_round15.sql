-- Kaidō Fleet 0019 (round 15): late-check reminders, licence register, company confirm window,
-- 一斉指示 with read receipts, safety-training log, location retention, monthly hours guide,
-- job report photos/signature, machine history. Safe to run more than once.

-- =====================================================================
-- (11) 確認の目安（分）: our own company rule, not a legal number.
-- =====================================================================
alter table companies add column if not exists confirm_window_min int not null default 30;
alter table companies add column if not exists remind_after_min int not null default 30;   -- (2) driver reminder
alter table companies add column if not exists escalate_after_min int not null default 30; -- (2) then the manager
alter table companies add column if not exists post_check_by time not null default '20:00'; -- (2) 運転後 expected by
alter table companies add column if not exists location_keep_days int not null default 365; -- (7)
do $$ begin
  alter table companies add constraint companies_round15_check check (
    confirm_window_min between 5 and 240 and remind_after_min between 5 and 240
    and escalate_after_min between 5 and 240 and location_keep_days between 30 and 1095);
exception when duplicate_object then null; end $$;

create or replace function check_rule() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('confirm_window_min', confirm_window_min, 'remind_after_min', remind_after_min,
    'escalate_after_min', escalate_after_min, 'post_check_by', to_char(post_check_by, 'HH24:MI'),
    'location_keep_days', location_keep_days)
  from companies where id = my_company();
$$;

-- Any argument left null keeps its current value.
create or replace function set_check_rule(p_minutes int default null, p_remind int default null, p_escalate int default null,
  p_post_by text default null, p_keep_days int default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_minutes is not null and (p_minutes < 5 or p_minutes > 240) then raise exception '確認の目安は 5〜240 分で指定してください'; end if;
  if p_remind is not null and (p_remind < 5 or p_remind > 240) then raise exception '通知までの時間は 5〜240 分で指定してください'; end if;
  if p_escalate is not null and (p_escalate < 5 or p_escalate > 240) then raise exception '管理者への通知は 5〜240 分で指定してください'; end if;
  if p_keep_days is not null and (p_keep_days < 30 or p_keep_days > 1095) then raise exception '保存期間は 30〜1095 日で指定してください'; end if;
  update companies set confirm_window_min = coalesce(p_minutes, confirm_window_min),
    remind_after_min = coalesce(p_remind, remind_after_min), escalate_after_min = coalesce(p_escalate, escalate_after_min),
    post_check_by = coalesce(p_post_by::time, post_check_by), location_keep_days = coalesce(p_keep_days, location_keep_days)
  where id = my_company();
  return check_rule();
end $$;

create or replace function confirm_window() returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select confirm_window_min from companies where id = my_company()), 30);
$$;

create or replace function confirm_checks(ids uuid[], p_method check_method)
returns integer language plpgsql security definer set search_path = public as $$
declare n int; nm text; rl text; w int := confirm_window();
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_method is null then raise exception '確認の方法（対面・ビデオ通話・電話）を選んでください'; end if;
  select display_name into nm from members where user_id = auth.uid();
  rl := confirmer_role(auth.uid(), (now() at time zone 'Asia/Tokyo')::date);
  perform set_config('fleet.confirming', 'on', true);
  update checks c set confirmed_by = auth.uid(), confirmed_at = now(), confirmed_role = rl, confirmed_name = nm, confirm_method = p_method
  where c.id = any(ids) and c.company_id = my_company() and c.confirmed_at is null and c.driver_id <> auth.uid()
    and c.checked_at > now() - make_interval(mins => w)
    and c.alcohol_mg_per_l = 0 and c.feeling_ok and c.inspection_ok;
  get diagnostics n = row_count;
  return n;
end $$;

-- record_book: the late flag follows the company window (same columns as before).
do $$ declare def text; begin
  select pg_get_functiondef('record_book'::regproc) into def;
  if position('confirm_delay_min > 30' in def) > 0 then
    execute replace(def, 'c.confirm_delay_min > 30', 'c.confirm_delay_min > confirm_window()');
  end if;
end $$;

-- =====================================================================
-- (1) 運転免許の確認（安全運転管理者の業務）
-- =====================================================================
create table if not exists licences (
  user_id uuid primary key,
  company_id uuid not null references companies on delete cascade,
  number_last4 text,              -- only the last 4 digits are kept
  class text,                     -- 普通 / 準中型 / 中型 / 大型 など
  expires_on date,
  checked_on date,
  checked_by uuid,
  checked_name text,
  updated_at timestamptz not null default now()
);
alter table licences enable row level security;
drop policy if exists lic_read on licences;
create policy lic_read on licences for select using (company_id = my_company() and (user_id = auth.uid() or is_manager()));

create or replace function set_licence(p_user uuid, p_number text, p_class text, p_expires date, p_checked date default null)
returns void language plpgsql security definer set search_path = public as $$
declare digits text := regexp_replace(coalesce(p_number, ''), '\D', '', 'g');
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if not exists (select 1 from members where user_id = p_user and company_id = my_company()) then raise exception '見つかりません'; end if;
  insert into licences (user_id, company_id, number_last4, class, expires_on, checked_on, checked_by, checked_name, updated_at)
  values (p_user, my_company(), nullif(right(digits, 4), ''), nullif(p_class, ''), p_expires,
          coalesce(p_checked, (now() at time zone 'Asia/Tokyo')::date), auth.uid(),
          (select display_name from members where user_id = auth.uid()), now())
  on conflict (user_id) do update set number_last4 = coalesce(excluded.number_last4, licences.number_last4),
    class = coalesce(excluded.class, licences.class), expires_on = coalesce(excluded.expires_on, licences.expires_on),
    checked_on = excluded.checked_on, checked_by = excluded.checked_by, checked_name = excluded.checked_name, updated_at = now();
end $$;

-- One row per active member. status: ok / soon (≤30 days) / expired / missing; check_old = last check over a year ago.
create or replace function team_licences() returns table (user_id uuid, name text, role member_role, number_last4 text,
  class text, expires_on date, days_left int, checked_on date, checked_name text, status text, check_old boolean)
language sql stable security definer set search_path = public as $$
  select m.user_id, m.display_name, m.role, l.number_last4, l.class, l.expires_on,
         l.expires_on - (now() at time zone 'Asia/Tokyo')::date, l.checked_on, l.checked_name,
         case when l.expires_on is null then 'missing'
              when l.expires_on < (now() at time zone 'Asia/Tokyo')::date then 'expired'
              when l.expires_on <= (now() at time zone 'Asia/Tokyo')::date + 30 then 'soon' else 'ok' end,
         l.checked_on is null or l.checked_on < (now() at time zone 'Asia/Tokyo')::date - 365
  from members m left join licences l on l.user_id = m.user_id
  where m.company_id = my_company() and m.active is not false
    and (is_manager() or m.user_id = auth.uid())
  order by m.display_name;
$$;

create or replace function my_licence() returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(t) from team_licences() t where t.user_id = auth.uid();
$$;

-- compliance_due also lists licences (expired, ≤30 days, not entered).
create or replace function compliance_due() returns table(kind text, name text, due date, note text)
language sql stable set search_path = public as $$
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
  union all
  select '免許', l.name, l.expires_on,
         case l.status when 'expired' then '運転免許の期限切れ' when 'soon' then '運転免許の更新（30日以内）' else '運転免許の未登録' end
  from team_licences() l where l.status <> 'ok' and l.role = 'driver' and is_manager()
  order by 3 nulls first
$$;

-- =====================================================================
-- (2) 点呼の遅れ: remind the driver, then the managers.
-- =====================================================================
create table if not exists check_reminders (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  driver_id uuid not null,
  day date not null,
  kind check_kind not null,          -- pre = drove with no 運転前, post = 運転後 is late
  step text not null check (step in ('driver', 'manager')),
  created_at timestamptz not null default now(),
  unique (driver_id, day, kind, step)
);
alter table check_reminders enable row level security;
drop policy if exists rem_read on check_reminders;
create policy rem_read on check_reminders for select using (company_id = my_company() and (driver_id = auth.uid() or is_manager()));

-- Per driver who worked that day: what is missing and since when.
-- missing: null (fine) / 'pre' (drove with no 運転前) / 'post' (運転後 is late).
create or replace function driver_day_status_for(p_day date, p_company uuid)
returns table (driver_id uuid, driver text, vehicle_id uuid, vehicle text, first_drive_at timestamptz, last_drive_end timestamptz,
  pre_at timestamptz, post_at timestamptz, missing text, late_since timestamptz, late_min int, reminded_at timestamptz, escalated_at timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  with co as (select c.* from companies c where c.id = coalesce(p_company, my_company())),
  dr as (
    select d.driver_id, min(d.started_at) first_at, max(coalesce(d.ended_at, d.started_at)) last_end,
           bool_or(d.ended_at is null) driving,
           (array_agg(d.vehicle_id order by d.started_at desc))[1] vehicle_id,
           (array_agg(d.id order by d.started_at desc))[1] last_drive
    from drives d, co where d.company_id = co.id and d.driver_id is not null
      and (d.started_at at time zone 'Asia/Tokyo')::date = p_day
    group by d.driver_id),
  ck as (
    select c.driver_id, min(c.checked_at) filter (where c.kind = 'pre') pre_first,
           max(c.checked_at) filter (where c.kind = 'pre') pre_last,
           max(c.checked_at) filter (where c.kind = 'post') post_last,
           (array_agg(c.vehicle_id order by c.checked_at desc))[1] vehicle_id
    from checks c, co where c.company_id = co.id and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day
    group by c.driver_id),
  ppl as (select coalesce(dr.driver_id, ck.driver_id) driver_id, dr.first_at, dr.last_end, dr.driving, dr.last_drive,
                 coalesce(dr.vehicle_id, ck.vehicle_id) vehicle_id, ck.pre_first, ck.pre_last, ck.post_last
          from dr full join ck on ck.driver_id = dr.driver_id),
  st as (
    select p.*, co.remind_after_min, co.escalate_after_min,
      case
        when p.first_at is not null and (p.pre_first is null or p.pre_first > p.first_at + interval '5 minutes') then 'pre'
        when p.pre_last is not null and (p.post_last is null or p.post_last < p.pre_last) and not coalesce(p.driving, false)
             and (
               -- back at the depot after the last drive
               exists (select 1 from drives d join vehicles v on v.id = d.vehicle_id join offices o on o.id = v.office_id
                       where d.id = p.last_drive and o.depot is not null
                         and st_dwithin(st_endpoint(d.route::geometry)::geography, o.depot, 300))
               -- or past the company's 運転後 time
               or now() > ((p_day + co.post_check_by) at time zone 'Asia/Tokyo'))
          then 'post' end missing,
      case
        when p.first_at is not null and (p.pre_first is null or p.pre_first > p.first_at + interval '5 minutes') then p.first_at
        else greatest(coalesce(p.last_end, p.pre_last), case when now() > ((p_day + co.post_check_by) at time zone 'Asia/Tokyo')
                      and not exists (select 1 from drives d join vehicles v on v.id = d.vehicle_id join offices o on o.id = v.office_id
                                      where d.id = p.last_drive and o.depot is not null
                                        and st_dwithin(st_endpoint(d.route::geometry)::geography, o.depot, 300))
                      then ((p_day + co.post_check_by) at time zone 'Asia/Tokyo') end) end since
    from ppl p, co)
  select s.driver_id, m.display_name, s.vehicle_id, v.name, s.first_at, s.last_end, s.pre_first, s.post_last,
         s.missing, case when s.missing is not null then s.since end,
         case when s.missing is not null then greatest(0, (extract(epoch from now() - s.since) / 60)::int) end,
         (select r.created_at from check_reminders r where r.driver_id = s.driver_id and r.day = p_day and r.kind::text = s.missing and r.step = 'driver'),
         (select r.created_at from check_reminders r where r.driver_id = s.driver_id and r.day = p_day and r.kind::text = s.missing and r.step = 'manager')
  from st s join members m on m.user_id = s.driver_id left join vehicles v on v.id = s.vehicle_id
  where p_company is not null or is_manager() or s.driver_id = auth.uid()
  order by s.missing nulls last, m.display_name
$$;

-- Runs every 5 minutes (pg_cron). Step 1 pushes the driver; step 2 raises a missing_check alert, which pushes the managers.
create or replace function check_reminder_sweep() returns int
language plpgsql security definer set search_path = public as $$
declare co record; s record; n int := 0; today date := (now() at time zone 'Asia/Tokyo')::date; rid uuid;
begin
  for co in select * from companies loop
    for s in select * from driver_day_status_for(today, co.id) where missing is not null loop
      if s.late_min >= co.remind_after_min then
        insert into check_reminders (company_id, driver_id, day, kind, step) values (co.id, s.driver_id, today, s.missing::check_kind, 'driver')
        on conflict do nothing returning id into rid;
        if rid is not null then n := n + 1; end if;
      end if;
      if s.late_min >= co.remind_after_min + co.escalate_after_min then
        insert into check_reminders (company_id, driver_id, day, kind, step) values (co.id, s.driver_id, today, s.missing::check_kind, 'manager')
        on conflict do nothing returning id into rid;
        if rid is not null then
          insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
          values (co.id, 'missing_check', s.vehicle_id, s.driver_id, rid,
                  format('%s（%s）%s', s.driver, coalesce(s.vehicle, '車両なし'), case s.missing when 'pre' then '運転前の点呼なしで運転' else '運転後の点呼がまだ' end),
                  format('%s分たっても記録がありません。本人には通知済みです。', s.late_min));
          n := n + 1;
        end if;
      end if;
    end loop;
  end loop;
  return n;
end $$;

-- A late check that arrives closes the open missing_check alert for that driver and day.
create or replace function close_missing_on_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update alerts a set resolved_at = now() from check_reminders r
  where a.ref_id = r.id and a.kind = 'missing_check' and a.resolved_at is null
    and r.driver_id = new.driver_id and r.day = (new.checked_at at time zone 'Asia/Tokyo')::date and r.kind = new.kind;
  return new;
end $$;
drop trigger if exists checks_close_missing on checks;
create trigger checks_close_missing after insert on checks for each row execute function close_missing_on_check();


-- Wording trigger: a missing_check raised by the reminder sweep keeps its own 運転前/運転後 title.
do $$ declare def text; begin
  select pg_get_functiondef('alerts_wording'::regproc) into def;
  if position('check_reminders' in def) = 0 then
    def := replace(def, $q$new.title := format('%s 運転後のアルコールチェック未実施', who);$q$,
      $q$if exists (select 1 from check_reminders r where r.id = new.ref_id) then
      new.title := format('%s %s', who, case (select r.kind from check_reminders r where r.id = new.ref_id)
                     when 'pre' then '運転前のアルコールチェックなしで運転' else '運転後のアルコールチェックがまだ' end);
      return new;
    end if;
    new.title := format('%s 運転後のアルコールチェック未実施', who);$q$);
    execute def;
  end if;
end $$;

-- =====================================================================
-- (6) 一斉指示 (weather, disaster, anything) with 確認 receipts
-- =====================================================================
create table if not exists instructions (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  body text not null check (length(body) between 1 and 1000),
  targets uuid[],                    -- null = everyone active
  created_by uuid not null,
  created_name text,
  created_at timestamptz not null default now()
);
create table if not exists instruction_acks (
  instruction_id uuid not null references instructions on delete cascade,
  user_id uuid not null,
  acked_at timestamptz not null default now(),
  primary key (instruction_id, user_id)
);
alter table instructions enable row level security;
alter table instruction_acks enable row level security;

create or replace function send_instruction(p_text text, p_targets uuid[] default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare iid uuid;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if coalesce(btrim(p_text), '') = '' then raise exception '指示の内容を入力してください'; end if;
  insert into instructions (company_id, body, targets, created_by, created_name)
  values (my_company(), btrim(p_text), nullif(p_targets, '{}'), auth.uid(), (select display_name from members where user_id = auth.uid()))
  returning id into iid;
  return iid;
end $$;

create or replace function ack_instruction(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from instructions i where i.id = p_id and i.company_id = my_company()) then raise exception '見つかりません'; end if;
  insert into instruction_acks (instruction_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
end $$;

-- Managers: every instruction with who has confirmed. acks/waiting are [{user_id, name, at}].
create or replace function instruction_list(p_days int default 30) returns table (id uuid, body text, created_at timestamptz,
  created_name text, total int, acked int, acks jsonb, waiting jsonb)
language sql stable security definer set search_path = public as $$
  with i as (select * from instructions where company_id = my_company() and is_manager()
             and created_at > now() - make_interval(days => p_days)),
  t as (select i.id, m.user_id, m.display_name, a.acked_at from i join members m on m.company_id = i.company_id
          and m.active is not false and m.user_id <> i.created_by and (i.targets is null or m.user_id = any(i.targets))
        left join instruction_acks a on a.instruction_id = i.id and a.user_id = m.user_id)
  select i.id, i.body, i.created_at, i.created_name,
         (select count(*) from t where t.id = i.id)::int, (select count(acked_at) from t where t.id = i.id)::int,
         coalesce((select jsonb_agg(jsonb_build_object('user_id', user_id, 'name', display_name, 'at', acked_at) order by acked_at)
                   from t where t.id = i.id and acked_at is not null), '[]'),
         coalesce((select jsonb_agg(jsonb_build_object('user_id', user_id, 'name', display_name) order by display_name)
                   from t where t.id = i.id and acked_at is null), '[]')
  from i order by i.created_at desc;
$$;

-- Drivers (app): instructions for me in the last 7 days, newest first.
create or replace function my_instructions() returns table (id uuid, body text, created_at timestamptz, created_name text, acked_at timestamptz)
language sql stable security definer set search_path = public as $$
  select i.id, i.body, i.created_at, i.created_name, a.acked_at
  from instructions i left join instruction_acks a on a.instruction_id = i.id and a.user_id = auth.uid()
  where i.company_id = my_company() and i.created_by <> auth.uid() and (i.targets is null or auth.uid() = any(i.targets))
    and i.created_at > now() - interval '7 days'
  order by i.created_at desc;
$$;

-- =====================================================================
-- (5) 安全運転の指導・教育の記録
-- =====================================================================
create table if not exists trainings (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  held_on date not null,
  topic text not null,
  note text,
  attendees uuid[] not null default '{}',
  created_by uuid, created_name text,
  created_at timestamptz not null default now()
);
alter table trainings enable row level security;
alter table alerts add column if not exists training_id uuid references trainings on delete set null;

create or replace function add_training(p_held date, p_topic text, p_note text, p_attendees uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if coalesce(btrim(p_topic), '') = '' then raise exception '内容を入力してください'; end if;
  insert into trainings (company_id, held_on, topic, note, attendees, created_by, created_name)
  values (my_company(), coalesce(p_held, (now() at time zone 'Asia/Tokyo')::date), btrim(p_topic), nullif(btrim(p_note), ''),
          coalesce((select array_agg(u) from unnest(p_attendees) u where exists (select 1 from members m where m.user_id = u and m.company_id = my_company())), '{}'),
          auth.uid(), (select display_name from members where user_id = auth.uid()))
  returning id into tid;
  return tid;
end $$;

create or replace function training_list(p_from date default null, p_to date default null) returns table (id uuid, held_on date,
  topic text, note text, attendees jsonb, created_name text, alerts int)
language sql stable security definer set search_path = public as $$
  select t.id, t.held_on, t.topic, t.note,
         coalesce((select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', m.display_name) order by m.display_name)
                   from members m where m.user_id = any(t.attendees)), '[]'),
         t.created_name, (select count(*) from alerts a where a.training_id = t.id)::int
  from trainings t where t.company_id = my_company() and is_manager()
    and t.held_on between coalesce(p_from, '2000-01-01') and coalesce(p_to, '2100-01-01')
  order by t.held_on desc, t.created_at desc;
$$;

-- 「指導した」: close a speeding (or other) alert with a one-person 個別指導 record, or link it to an existing training.
create or replace function coach_alert(p_alert uuid, p_note text default null, p_training uuid default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare a alerts; tid uuid := p_training;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into a from alerts where id = p_alert and company_id = my_company();
  if a.id is null then raise exception '見つかりません'; end if;
  if tid is null then
    insert into trainings (company_id, held_on, topic, note, attendees, created_by, created_name)
    values (a.company_id, (now() at time zone 'Asia/Tokyo')::date, '個別指導：' || a.title, nullif(btrim(p_note), ''),
            case when a.driver_id is null then '{}' else array[a.driver_id] end,
            auth.uid(), (select display_name from members where user_id = auth.uid()))
    returning id into tid;
  elsif not exists (select 1 from trainings where id = tid and company_id = my_company()) then raise exception '見つかりません';
  end if;
  update alerts set training_id = tid, resolved_at = coalesce(resolved_at, now()), resolved_by = coalesce(resolved_by, auth.uid())
  where id = p_alert;
  return tid;
end $$;

-- =====================================================================
-- (7) 位置情報の保存期間: points older than the company's setting are deleted (drive totals stay).
-- =====================================================================
create or replace function purge_old_locations() returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0; k int;
begin
  delete from drive_points p using drives d, companies c
  where p.drive_id = d.id and c.id = d.company_id and d.started_at < now() - make_interval(days => c.location_keep_days);
  get diagnostics k = row_count; n := n + k;
  update drives d set route = null from companies c
  where c.id = d.company_id and d.route is not null and d.started_at < now() - make_interval(days => c.location_keep_days);
  get diagnostics k = row_count; n := n + k;
  update stops s set position = null from companies c
  where c.id = s.company_id and s.position is not null and s.arrived_at < now() - make_interval(days => c.location_keep_days);
  get diagnostics k = row_count; n := n + k;
  return n;
end $$;

-- =====================================================================
-- (8) 月の時間（目安）: driving, on site, and the day from first check to last check or drive.
-- Overtime here is a rough guide (hours past 8 a day), not a payroll or legal figure.
-- =====================================================================
create or replace function hours_month(p_month date default (now() at time zone 'Asia/Tokyo')::date)
returns table (user_id uuid, name text, days int, drive_h numeric, site_h numeric, work_h numeric, over_h numeric,
  over_year_h numeric, warn text)
language sql stable security definer set search_path = public as $$
  with b as (select date_trunc('month', p_month)::date m0, (date_trunc('month', p_month) + interval '1 month')::date m1,
                    date_trunc('year', p_month)::date y0),
  ev as (  -- every timestamp a person was working, per day
    select c.driver_id uid, (c.checked_at at time zone 'Asia/Tokyo')::date dd, c.checked_at t0, c.checked_at t1
      from checks c where c.company_id = my_company()
    union all
    select d.driver_id, (d.started_at at time zone 'Asia/Tokyo')::date, d.started_at, coalesce(d.ended_at, d.started_at)
      from drives d where d.company_id = my_company() and d.driver_id is not null
    union all
    select j.driver_id, (j.arrived_at at time zone 'Asia/Tokyo')::date, j.arrived_at, coalesce(j.finished_at, j.arrived_at)
      from jobs j where j.company_id = my_company() and j.driver_id is not null and j.arrived_at is not null),
  dy as (select uid, dd, extract(epoch from max(t1) - min(t0)) / 3600 h from ev, b
          where dd >= b.y0 and dd < b.m1 group by uid, dd),
  mo as (select uid, count(*) days, sum(h) work_h, sum(greatest(h - 8, 0)) over_h from dy, b where dd >= b.m0 group by uid),
  yr as (select uid, sum(greatest(h - 8, 0)) over_y from dy group by uid),
  dv as (select d.driver_id uid, sum(extract(epoch from coalesce(d.ended_at, d.started_at) - d.started_at)
                 - coalesce((select sum(extract(epoch from s.left_at - s.arrived_at)) from stops s
                             where s.drive_id = d.id and s.left_at is not null), 0)) / 3600 h
         from drives d, b where d.company_id = my_company() and (d.started_at at time zone 'Asia/Tokyo')::date >= b.m0
           and (d.started_at at time zone 'Asia/Tokyo')::date < b.m1 group by 1),
  st as (select j.driver_id uid, sum(extract(epoch from j.finished_at - j.arrived_at)) / 3600 h
         from jobs j, b where j.company_id = my_company() and j.finished_at is not null and j.arrived_at is not null
           and (j.arrived_at at time zone 'Asia/Tokyo')::date >= b.m0 and (j.arrived_at at time zone 'Asia/Tokyo')::date < b.m1 group by 1)
  select m.user_id, m.display_name, coalesce(mo.days, 0)::int, round(coalesce(dv.h, 0), 1), round(coalesce(st.h, 0), 1),
         round(coalesce(mo.work_h, 0), 1), round(coalesce(mo.over_h, 0), 1), round(coalesce(yr.over_y, 0), 1),
         case when coalesce(yr.over_y, 0) >= 720 then '年720時間を超えています（目安）'
              when coalesce(mo.over_h, 0) >= 45 then '月45時間を超えています（目安）'
              when coalesce(mo.over_h, 0) >= 36 then '月45時間に近づいています（目安）' end
  from members m left join mo on mo.uid = m.user_id left join yr on yr.uid = m.user_id
  left join dv on dv.uid = m.user_id left join st on st.uid = m.user_id
  where m.company_id = my_company() and m.active is not false and (is_manager() or m.user_id = auth.uid())
  order by coalesce(mo.over_h, 0) desc, m.display_name;
$$;

-- =====================================================================
-- (3) 作業報告書: photos, finger signature, PDF (files live in fleet-photos/<company>/jobs/<job>/)
-- =====================================================================
alter table jobs add column if not exists photos jsonb not null default '[]';  -- [{path, when: before|after}]
alter table jobs add column if not exists signature_path text;
alter table jobs add column if not exists report_path text;
alter table jobs add column if not exists signed_at timestamptz;

create or replace function attach_job_report(p_job uuid, p_photos jsonb default null, p_signature_path text default null,
  p_signed_by text default null, p_report_path text default null) returns void
language plpgsql security definer set search_path = public as $$
declare j jobs; pre text;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '見つかりません'; end if;
  if j.driver_id is distinct from auth.uid() and not is_manager() then raise exception '担当の作業ではありません'; end if;
  pre := my_company()::text || '/jobs/' || p_job::text || '/';
  if (p_signature_path is not null and left(p_signature_path, length(pre)) <> pre)
     or (p_report_path is not null and left(p_report_path, length(pre)) <> pre)
     or exists (select 1 from jsonb_array_elements(coalesce(p_photos, '[]')) e where left(e->>'path', length(pre)) <> pre) then
    raise exception 'ファイルの場所が正しくありません';
  end if;
  update jobs set photos = case when p_photos is null then photos else photos || p_photos end,
                  signature_path = coalesce(p_signature_path, signature_path),
                  signed_by = coalesce(nullif(p_signed_by, ''), signed_by),
                  signed_at = case when p_signature_path is not null then now() else signed_at end,
                  report_path = coalesce(p_report_path, report_path)
  where id = p_job;
end $$;

-- =====================================================================
-- (10) この機械の履歴 for the job screen (any member of the company)
-- =====================================================================
create or replace function equipment_history(p_equipment uuid, p_limit int default 10) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('kind', e.kind, 'model', e.model, 'serial', e.serial, 'installed_on', e.installed_on, 'note', e.note,
    'jobs', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
       select jsonb_build_object('at', coalesce(j.finished_at, j.arrived_at, j.window_start), 'kind_ja', job_kind_ja(j.kind),
              'title', j.title, 'status', j.status, 'note', j.result_note, 'parts', j.parts, 'driver', m.display_name) x
       from jobs j left join members m on m.user_id = j.driver_id
       where j.equipment_id = e.id and j.status in ('done', 'parts')
       order by coalesce(j.finished_at, j.arrived_at) desc limit p_limit) q), '[]'))
  from equipment e where e.id = p_equipment and e.company_id = my_company();
$$;

-- =====================================================================
-- Push: reminders and instructions go out like alerts do.
-- =====================================================================
create or replace function push_notify_other() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'check_reminders' then
    if new.step <> 'driver' then return new; end if;
  end if;
  begin
    perform net.http_post(url := 'https://goggbxvnwlqbvtruhlho.supabase.co/functions/v1/push',
      body := case tg_table_name when 'check_reminders' then jsonb_build_object('remind_id', new.id)
                                 else jsonb_build_object('instruction_id', new.id) end,
      headers := '{"Content-Type":"application/json"}'::jsonb);
  exception when others then null;  -- never block the insert
  end;
  return new;
end $$;
drop trigger if exists reminders_push on check_reminders;
create trigger reminders_push after insert on check_reminders for each row execute function push_notify_other();
drop trigger if exists instructions_push on instructions;
create trigger instructions_push after insert on instructions for each row execute function push_notify_other();

-- =====================================================================
-- Schedules (Supabase pg_cron). Skipped quietly where pg_cron isn't available.
-- =====================================================================
do $$ begin
  create extension if not exists pg_cron;
  perform cron.schedule('fleet-check-reminders', '*/5 * * * *', 'select public.check_reminder_sweep()');
  perform cron.schedule('fleet-purge-locations', '30 18 * * *', 'select public.purge_old_locations()');  -- 03:30 JST
exception when others then raise notice 'pg_cron not set up: %', sqlerrm;
end $$;

-- =====================================================================
-- Grants: only the functions people call.
-- =====================================================================
revoke all on function check_reminder_sweep(), purge_old_locations(), close_missing_on_check(), push_notify_other() from public, anon, authenticated;
revoke all on function check_rule(), set_check_rule(int, int, int, text, int), confirm_window(), set_licence(uuid, text, text, date, date),
  team_licences(), my_licence(), send_instruction(text, uuid[]), ack_instruction(uuid),
  instruction_list(int), my_instructions(), add_training(date, text, text, uuid[]), training_list(date, date),
  coach_alert(uuid, text, uuid), hours_month(date), attach_job_report(uuid, jsonb, text, text, text), equipment_history(uuid, int)
  from public, anon;
grant execute on function check_rule(), set_check_rule(int, int, int, text, int), confirm_window(), set_licence(uuid, text, text, date, date),
  team_licences(), my_licence(), send_instruction(text, uuid[]), ack_instruction(uuid),
  instruction_list(int), my_instructions(), add_training(date, text, text, uuid[]), training_list(date, date),
  coach_alert(uuid, text, uuid), hours_month(date), attach_job_report(uuid, jsonb, text, text, text), equipment_history(uuid, int)
  to authenticated;
-- What people call: today's (or a day's) check status, managers see everyone, drivers themselves.
create or replace function driver_day_status(p_day date default (now() at time zone 'Asia/Tokyo')::date)
returns table (driver_id uuid, driver text, vehicle_id uuid, vehicle text, first_drive_at timestamptz, last_drive_end timestamptz,
  pre_at timestamptz, post_at timestamptz, missing text, late_since timestamptz, late_min int, reminded_at timestamptz, escalated_at timestamptz)
language sql stable security definer set search_path = public as $$ select * from driver_day_status_for(p_day, null) $$;
revoke all on function driver_day_status_for(date, uuid) from public, anon, authenticated;
revoke all on function driver_day_status(date) from public, anon;
grant execute on function driver_day_status(date) to authenticated;
