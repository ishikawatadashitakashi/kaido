-- Kaidō Fleet 0009: every check names its detector (portable ones for 直行直帰), Japanese 氏名 for records,
-- members who leave are switched off, one-time invite codes per driver, speeding disputes only add a note,
-- company holidays and 年末年始 (with 休日出勤), 事故・ヒヤリハット reports, and a warning when a phone stops
-- sending its location. Safe to run more than once.

alter type alert_kind add value if not exists 'incident';
alter type alert_kind add value if not exists 'location';

-- ---------- Detectors: office units and portable ones carried in a van ----------
alter table detectors add column if not exists kind text not null default 'office';
alter table detectors drop constraint if exists detectors_kind;
alter table detectors add constraint detectors_kind check (kind in ('office', 'portable'));
alter table detectors add column if not exists vehicle_id uuid references vehicles on delete set null;  -- the van a portable one rides in

-- Every new check must name the detector it used. Old records keep what they had.
create or replace function checks_need_detector() returns trigger
language plpgsql as $$
begin
  if new.detector_id is null and current_setting('fleet.seeding', true) is distinct from 'on' then
    raise exception '使った検知器を選んでください（直行・直帰は車に積んだ携帯型）';
  end if;
  return new;
end $$;
drop trigger if exists checks_need_detector on checks;
create trigger checks_need_detector before insert on checks for each row execute function checks_need_detector();

-- What a driver's phone offers: the van's portable detector first, then the office ones.
create or replace function my_detectors(p_vehicle uuid)
returns table (id uuid, name text, kind text)
language sql stable security invoker set search_path = public as $$
  select d.id, d.name, d.kind from detectors d
  where d.company_id = my_company() and d.retired_on is null
  order by (d.vehicle_id = p_vehicle) desc nulls last, d.kind = 'office' desc, d.name
$$;

-- ---------- Members: 氏名, leaving, invites ----------
alter table members add column if not exists active boolean not null default true;
alter table members add column if not exists left_on date;
alter table members add column if not exists location_status text;        -- always / when_in_use / denied / off
alter table members add column if not exists location_status_at timestamptz;

-- Someone who has left sees nothing: every policy goes through my_company().
create or replace function my_company() returns uuid
language sql stable security definer set search_path = public as
$$ select company_id from members where user_id = auth.uid() and active $$;
create or replace function is_manager() returns boolean
language sql stable security definer set search_path = public as
$$ select exists(select 1 from members where user_id = auth.uid() and active and role in ('manager','admin')) $$;

-- The name that goes on records. Past records keep the name they were signed with.
create or replace function set_my_name(p_name text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception '氏名を入力してください'; end if;
  update members set display_name = trim(p_name) where user_id = auth.uid();
  update safety_managers set name = trim(p_name) where user_id = auth.uid() and ended_on is null;
end $$;

create or replace function set_member_active(p_user uuid, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_user = auth.uid() then raise exception '自分は無効にできません'; end if;
  update members set active = p_active, left_on = case when p_active then null else (now() at time zone 'Asia/Tokyo')::date end
  where user_id = p_user and company_id = my_company();
  if not found then raise exception '見つかりません'; end if;
  if not p_active then
    update safety_managers set ended_on = (now() at time zone 'Asia/Tokyo')::date where user_id = p_user and ended_on is null;
  end if;
end $$;

create table if not exists invites (
  code text primary key default upper(substr(md5(random()::text), 1, 6)),
  company_id uuid not null references companies on delete cascade,
  office_id uuid references offices on delete set null,
  name text not null,                          -- who it is for, shown when they join
  created_by uuid references members (user_id),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days',
  used_by uuid,
  used_at timestamptz
);
alter table invites enable row level security;
drop policy if exists co_read on invites;
create policy co_read on invites for select using (company_id = my_company() and is_manager());

create or replace function create_invite(p_name text) returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception '氏名を入力してください'; end if;
  insert into invites (company_id, office_id, name, created_by)
  select m.company_id, m.office_id, trim(p_name), auth.uid() from members m where m.user_id = auth.uid()
  returning code into c;
  return c;
end $$;

-- Joining: a one-time personal code (preferred) or the office code. Nobody switches company with a code,
-- and someone switched off can't come back in by themselves.
create or replace function join_company(code text, name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid; o uuid; inv invites; me members;
begin
  select * into me from members where user_id = auth.uid();
  select * into inv from invites i where i.code = upper(trim(join_company.code)) and i.used_at is null and i.expires_at > now();
  if inv.code is not null then c := inv.company_id; o := inv.office_id;
  else
    select id into c from companies where invite_code = upper(trim(join_company.code));
    if c is null then raise exception '招待コードが正しくないか、期限が切れています'; end if;
    select id into o from offices where company_id = c order by created_at limit 1;
  end if;
  if me.user_id is not null and me.company_id <> c then raise exception 'すでに別の会社に参加しています'; end if;
  if me.user_id is not null and not me.active then raise exception 'このアカウントは無効になっています。管理者に連絡してください'; end if;
  insert into members (user_id, company_id, office_id, display_name)
  values (auth.uid(), c, o, coalesce(nullif(trim(name), ''), inv.name))
  on conflict (user_id) do update set display_name = excluded.display_name;
  if inv.code is not null then update invites set used_by = auth.uid(), used_at = now() where invites.code = inv.code; end if;
  return c;
end $$;

-- ---------- Speeding: a driver may only explain, never edit ----------
alter table speed_events add column if not exists dispute_note text;
alter table speed_events add column if not exists disputed_at timestamptz;
drop policy if exists dispute on speed_events;
drop policy if exists coach on speed_events;
create policy coach on speed_events for update using (company_id = my_company() and is_manager());

create or replace function dispute_speed(p_event uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if length(trim(coalesce(p_note, ''))) < 2 then raise exception '理由を入力してください'; end if;
  update speed_events set disputed = true, dispute_note = trim(p_note), disputed_at = now()
  where id = p_event and driver_id = auth.uid() and company_id = my_company() and disputed_at is null;
  if not found then raise exception 'すでに送信済みか、見つかりません'; end if;
  update alerts set body = coalesce(body, '') || '　運転者の申し出: ' || trim(p_note) where ref_id = p_event;
end $$;

-- ---------- Holidays: 祝日, 年末年始, company days off ----------
create table if not exists company_holidays (
  company_id uuid not null references companies on delete cascade,
  day date not null,
  name text not null,
  primary key (company_id, day)
);
alter table company_holidays enable row level security;
drop policy if exists co_read on company_holidays;
drop policy if exists co_write on company_holidays;
create policy co_read on company_holidays for select using (company_id = my_company());
create policy co_write on company_holidays for all using (company_id = my_company() and is_manager()) with check (company_id = my_company() and is_manager());

-- Adds Japan's national holidays for 2026-2027 and 12/29-1/3. The manager removes any the office works.
create or replace function add_japan_holidays() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  insert into company_holidays (company_id, day, name)
  select my_company(), h.d::date, h.n from (values
    ('2026-01-01','元日'),('2026-01-02','年末年始'),('2026-01-03','年末年始'),('2026-01-12','成人の日'),('2026-02-11','建国記念の日'),
    ('2026-02-23','天皇誕生日'),('2026-03-20','春分の日'),('2026-04-29','昭和の日'),('2026-05-03','憲法記念日'),('2026-05-04','みどりの日'),
    ('2026-05-05','こどもの日'),('2026-05-06','振替休日'),('2026-07-20','海の日'),('2026-08-11','山の日'),('2026-09-21','敬老の日'),
    ('2026-09-22','国民の休日'),('2026-09-23','秋分の日'),('2026-10-12','スポーツの日'),('2026-11-03','文化の日'),('2026-11-23','勤労感謝の日'),
    ('2026-12-29','年末年始'),('2026-12-30','年末年始'),('2026-12-31','年末年始'),
    ('2027-01-01','元日'),('2027-01-02','年末年始'),('2027-01-03','年末年始'),('2027-01-11','成人の日'),('2027-02-11','建国記念の日'),
    ('2027-02-23','天皇誕生日'),('2027-03-21','春分の日'),('2027-03-22','振替休日'),('2027-04-29','昭和の日'),('2027-05-03','憲法記念日'),
    ('2027-05-04','みどりの日'),('2027-05-05','こどもの日'),('2027-07-19','海の日'),('2027-08-11','山の日'),('2027-09-20','敬老の日'),
    ('2027-09-23','秋分の日'),('2027-10-11','スポーツの日'),('2027-11-03','文化の日'),('2027-11-23','勤労感謝の日'),
    ('2027-12-29','年末年始'),('2027-12-30','年末年始'),('2027-12-31','年末年始')) h(d, n)
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- The day board knows holidays: a van is resting on its weekly day off or a company holiday,
-- and a van that does a check on such a day shows as 休日出勤.
drop function if exists day_board(date);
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
  order by van_no(v.name), v.name
$$;

-- ---------- 事故・ヒヤリハット ----------
create table if not exists incidents (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  vehicle_id uuid references vehicles on delete set null,
  driver_id uuid not null references members (user_id),
  drive_id uuid references drives on delete set null,
  kind text not null check (kind in ('accident', 'near_miss', 'damage')),   -- 事故 / ヒヤリハット / 車両の損傷
  occurred_at timestamptz not null,
  position geography(point),
  place text,
  description text not null,
  injured boolean not null default false,
  police boolean not null default false,       -- 警察に届けた
  photo_paths text[] not null default '{}',
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references members (user_id),
  manager_note text
);
create index if not exists incidents_co on incidents (company_id, occurred_at desc);
alter table incidents enable row level security;
drop policy if exists read_own_or_manager on incidents;
drop policy if exists insert_own on incidents;
drop policy if exists review on incidents;
create policy read_own_or_manager on incidents for select using (company_id = my_company() and (driver_id = auth.uid() or is_manager()));
create policy insert_own on incidents for insert with check (company_id = my_company() and driver_id = auth.uid());
create policy review on incidents for update using (company_id = my_company() and is_manager());

create or replace function on_incident_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text; d text;
begin
  select name into v from vehicles where id = new.vehicle_id;
  select display_name into d from members where user_id = new.driver_id;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body, created_at)
  values (new.company_id, 'incident', new.vehicle_id, new.driver_id, new.id,
          format('%s %s %s', coalesce(v, ''), coalesce(d, ''),
                 case new.kind when 'accident' then '事故の報告' when 'near_miss' then 'ヒヤリハット' else '車両の損傷' end),
          concat_ws('・', to_char(new.occurred_at at time zone 'Asia/Tokyo', 'MM/DD HH24:MI'), new.place,
                    case when new.injured then 'けが人あり' end, case when new.police then '警察に届出済み' end, left(new.description, 80)),
          new.created_at);
  return new;
end $$;
drop trigger if exists on_incident_insert on incidents;
create trigger on_incident_insert after insert on incidents for each row execute function on_incident_insert();

create or replace function review_incident(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  update incidents set reviewed_at = now(), reviewed_by = auth.uid(), manager_note = nullif(trim(p_note), '')
  where id = p_id and company_id = my_company();
  update alerts set resolved_at = now(), resolved_by = auth.uid() where ref_id = p_id and resolved_at is null;
end $$;

create or replace function incident_list(p_from date, p_to date)
returns table (id uuid, kind text, occurred_at timestamptz, vehicle text, ink text, driver text, place text,
               description text, injured boolean, police boolean, photos int, reviewed_at timestamptz, manager_note text)
language sql stable security invoker set search_path = public as $$
  select i.id, i.kind, i.occurred_at, v.name, v.ink, m.display_name, i.place, i.description, i.injured, i.police,
         cardinality(i.photo_paths), i.reviewed_at, i.manager_note
  from incidents i left join vehicles v on v.id = i.vehicle_id left join members m on m.user_id = i.driver_id
  where i.company_id = my_company() and (i.occurred_at at time zone 'Asia/Tokyo')::date between p_from and p_to
  order by i.occurred_at desc
$$;

-- ---------- Location: tell the manager when a phone can't record drives ----------
create or replace function report_location_status(p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare me members; was text;
begin
  select * into me from members where user_id = auth.uid() and active;
  if me.user_id is null then return; end if;
  was := me.location_status;
  update members set location_status = p_status, location_status_at = now() where user_id = me.user_id;
  if p_status in ('denied', 'when_in_use', 'off') and was is distinct from p_status then
    insert into alerts (company_id, kind, driver_id, title, body)
    values (me.company_id, 'location', me.user_id, me.display_name || ' 位置情報がオフ',
            case p_status when 'when_in_use' then '「常に許可」になっていないため、アプリを閉じると走行が記録されません'
                          else '位置情報が許可されていないため、走行が記録されません' end);
  elsif p_status = 'always' then
    update alerts set resolved_at = now() where driver_id = me.user_id and kind = 'location' and resolved_at is null;
  end if;
end $$;

-- ---------- Who may call what (same rule as 0008: our functions only, internal ones closed) ----------
do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e') loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['on_check_insert()', 'checks_frozen()', 'checks_time_guard()', 'checks_need_detector()', 'on_incident_insert()',
                           'raise_due_date_alerts()', 'detect_speeding(uuid,integer,integer)', 'detect_stops(uuid,integer)', 'confirmer_role(uuid,date)'] loop
    if to_regprocedure('public.' || f) is not null then
      execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    end if;
  end loop;
end $$;
