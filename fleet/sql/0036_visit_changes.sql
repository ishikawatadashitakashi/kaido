-- 0036: change a booked visit, tell the driver when today's work changes, and invite several people at once.
-- Until now 手配する told the office 「iPhoneに通知されます」 but nothing was sent: only managers got a push, for new emergencies.
-- The notice travels as an office instruction, which already reaches the phone and has a 「確認しました」 button.

alter table instructions add column if not exists job_id uuid references jobs on delete cascade;
create index if not exists instructions_job on instructions (job_id, created_at desc) where job_id is not null;

-- Is this visit on that day's list? Its own day, and today as well while it is unfinished and up to a week old: an emergency
-- taken at 23:40 was gone from the office's page and never reached the driver's phone once the clock passed midnight.
create or replace function job_on(j jobs, p_day date) returns boolean language sql stable set search_path = public as $$
  select job_day(j) = p_day or (p_day = (now() at time zone 'Asia/Tokyo')::date and j.status in ('open', 'assigned', 'on_site')
                                and job_day(j) between p_day - 7 and p_day - 1)
    -- finished late: also on the day it was really done, so it doesn't vanish from the driver's list on 完了
    or (j.status in ('done', 'parts') and job_day(j) between p_day - 7 and p_day - 1
        and (coalesce(j.finished_at, j.arrived_at) at time zone 'Asia/Tokyo')::date = p_day) $$;

-- The same moment job_day uses, so a day's list reads a week of visits instead of every visit the company ever had.
create index if not exists jobs_co_day on jobs (company_id, (coalesce(window_start, arrived_at, created_at)));

-- my_jobs as in 0020 (machine history, report files), day_jobs as in 0014; only the day rule changes.
create or replace function my_jobs(p_day date default (now() at time zone 'Asia/Tokyo')::date) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at,
      'arrived_at', j.arrived_at, 'arrived_how', j.arrived_how, 'finished_at', j.finished_at, 'result_note', j.result_note, 'parts', j.parts, 'signed_by', j.signed_by,
      'site', l.name, 'customer', l.customer, 'address', l.address, 'phone', l.phone, 'access_note', l.access_note, 'open_hours', l.open_hours,
      'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry),
      'equipment', e.kind, 'model', e.model, 'serial', e.serial, 'equipment_id', e.id, 'installed_on', e.installed_on,
      'photos', j.photos, 'signature_path', j.signature_path, 'signed_at', j.signed_at, 'report_path', j.report_path,
      'last_visit', (select jsonb_build_object('at', p.finished_at, 'title', p.title, 'note', p.result_note)
                       from jobs p where p.location_id = j.location_id and p.id <> j.id and p.finished_at < coalesce(j.window_start, now())
                       order by p.finished_at desc limit 1),
      'history', (select coalesce(jsonb_agg(h order by h->>'at' desc), '[]') from (
                    select jsonb_build_object('at', p.finished_at, 'kind_ja', job_kind_ja(p.kind), 'title', p.title,
                           'note', p.result_note, 'parts', p.parts, 'driver', pm.display_name) h
                    from jobs p left join members pm on pm.user_id = p.driver_id
                    where e.id is not null and p.equipment_id = e.id and p.id <> j.id and p.status in ('done', 'parts')
                    order by p.finished_at desc limit 5) q))
    order by j.priority = 'emergency' desc, coalesce(j.arrived_at, j.window_start, j.created_at)), '[]')
  from jobs j join locations l on l.id = j.location_id left join equipment e on e.id = j.equipment_id
  join members me on me.user_id = auth.uid() and me.company_id = j.company_id
  where (j.driver_id = auth.uid() or j.vehicle_id in (select c.vehicle_id from checks c where c.driver_id = auth.uid() and c.kind = 'pre'
            and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day))
    and coalesce(j.window_start, j.arrived_at, j.created_at) >= (p_day - 7)::timestamp at time zone 'Asia/Tokyo'
    and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
    and job_on(j, p_day) and j.status <> 'cancelled'
$$;

create or replace function day_jobs(p_day date, p_at timestamptz default now())
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  select coalesce(jsonb_agg(x order by x->>'start'), '[]') from (
    select jsonb_build_object(
      'id', j.id, 'kind', j.kind, 'kind_ja', job_kind_ja(j.kind), 'priority', j.priority, 'title', j.title, 'status', j.status,
      'window_start', j.window_start, 'window_end', j.window_end, 'due_at', j.due_at, 'created_at', j.created_at,
      'assigned_at', j.assigned_at, 'arrived_at', j.arrived_at, 'arrived_how', j.arrived_how, 'finished_at', j.finished_at,
      'start', coalesce(j.arrived_at, j.window_start, j.created_at),
      'est_min', job_minutes(j.kind), 'result_note', j.result_note, 'parts', j.parts,
      'vehicle_id', j.vehicle_id, 'vehicle', v.name, 'ink', v.ink, 'driver', m.display_name,
      'location_id', l.id, 'site', l.name, 'site_kind', l.kind, 'customer', l.customer, 'address', l.address, 'access_note', l.access_note,
      'lon', st_x(l.position::geometry), 'lat', st_y(l.position::geometry),
      'equipment', e.kind, 'model', e.model,
      -- how the promise is going
      'sla', case
        when j.status = 'cancelled' then 'cancelled'
        when j.arrived_at is not null and j.arrived_at <= coalesce(j.window_end, j.due_at, j.arrived_at) then 'ok'
        when j.arrived_at is not null then 'late'
        when coalesce(j.window_end, j.due_at) < p_at then 'breach'
        when j.priority in ('emergency', 'same_day') and j.due_at is not null and j.created_at < p_at and
             extract(epoch from p_at - j.created_at) > 0.75 * extract(epoch from j.due_at - j.created_at) then 'risk'
        when j.window_end is not null and j.window_end < p_at + interval '45 minutes' then 'risk'
        else 'ok' end) x
    from jobs j
    join locations l on l.id = j.location_id
    left join vehicles v on v.id = j.vehicle_id
    left join members m on m.user_id = j.driver_id
    left join equipment e on e.id = j.equipment_id
    where j.company_id = my_company() and coalesce(j.window_start, j.arrived_at, j.created_at) >= (p_day - 7)::timestamp at time zone 'Asia/Tokyo'
    and coalesce(j.window_start, j.arrived_at, j.created_at) < (p_day + 1)::timestamp at time zone 'Asia/Tokyo'
    and job_on(j, p_day)
      and (j.created_at <= p_at or j.window_start <= p_at + interval '2 days')
  ) q $$;

-- The person in the van today may also report a visit left over from an earlier day.
create or replace function report_job(p_job uuid, p_status text, p_note text default null, p_parts text default null,
                                      p_signed_by text default null, p_arrived timestamptz default null, p_finished timestamptz default null)
returns void language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '見つかりません'; end if;
  if j.driver_id is distinct from auth.uid() and not is_manager()
     and not exists (select 1 from checks c where c.driver_id = auth.uid() and c.vehicle_id = j.vehicle_id and c.kind = 'pre'
                     and job_on(j, (c.checked_at at time zone 'Asia/Tokyo')::date)) then
    raise exception '担当の作業ではありません';
  end if;
  if p_status not in ('on_site', 'done', 'parts') then raise exception '状態が正しくありません'; end if;
  update jobs set status = p_status, result_note = coalesce(p_note, result_note), parts = coalesce(p_parts, parts),
                  signed_by = coalesce(p_signed_by, signed_by), driver_id = coalesce(driver_id, auth.uid()),
                  arrived_at = coalesce(p_arrived, arrived_at, now()),
                  finished_at = case when p_status in ('done', 'parts') then coalesce(p_finished, finished_at, now()) else finished_at end
  where id = p_job;
  if j.kind = 'install' and p_status = 'done' and j.equipment_id is not null then
    update equipment set installed_on = (now() at time zone 'Asia/Tokyo')::date where id = j.equipment_id;
  end if;
end $$;

-- 「10:00〜12:00 」, 「12月24日 17:00まで 」; the date only when it isn't today.
create or replace function job_when(j jobs) returns text language sql stable set search_path = public as $$
  select case when j.window_start is null and coalesce(j.window_end, j.due_at) is null then ''
    else (select case when x.d = (now() at time zone 'Asia/Tokyo')::date then '' else to_char(x.d, 'FMMM月FMDD日 ') end
            from (select (coalesce(j.window_start, j.window_end, j.due_at) at time zone 'Asia/Tokyo')::date as d) x)
      || case when j.window_start is null then to_char(coalesce(j.window_end, j.due_at) at time zone 'Asia/Tokyo', 'FMHH24:MI') || 'まで '
              else to_char(j.window_start at time zone 'Asia/Tokyo', 'FMHH24:MI')
                   || coalesce('〜' || to_char(j.window_end at time zone 'Asia/Tokyo', 'FMHH24:MI'), '') || ' ' end end $$;

create or replace function job_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := (now() at time zone 'Asia/Tokyo')::date;
        was boolean := old.status = 'assigned' and old.driver_id is not null and job_on(old, today);
        isn boolean := new.status = 'assigned' and new.driver_id is not null and job_on(new, today);
        site text; what text;
begin
  -- Only the office changing today's work. The phone shows today only, so later days need no notice.
  if me is null or not is_manager() or not (was or isn) then return new; end if;
  begin   -- a notice that fails must never undo the change itself
  select name into site from locations where id = new.location_id;
  if was and (not isn or old.driver_id <> new.driver_id) and old.driver_id <> me then
    delete from instructions i where i.job_id = new.id and i.targets = array[old.driver_id]
      and not exists (select 1 from instruction_acks a where a.instruction_id = i.id);
    what := case when new.status = 'cancelled' then '作業が取り消されました'
                 when new.status = 'assigned' and not job_on(new, today) then '作業が' || to_char(job_day(new), 'FMMM月FMDD日') || 'に変わりました'
                 when new.status in ('open', 'assigned') then '作業の担当から外れました' end;
    if what is not null then
      insert into instructions (company_id, body, targets, created_by, created_name, job_id)
      values (new.company_id, left(what || '：' || job_when(old) || site, 1000), array[old.driver_id], me,
              (select display_name from members where user_id = me), new.id);
    end if;
  end if;
  if isn and new.driver_id <> me then
    what := case when not was or old.driver_id <> new.driver_id then '作業が入りました'
                 when old.window_start is distinct from new.window_start or old.window_end is distinct from new.window_end then '作業の時間が変わりました'
                 when old.title <> new.title or old.equipment_id is distinct from new.equipment_id then '作業の内容が変わりました' end;
    if what is not null then
      delete from instructions i where i.job_id = new.id and i.targets = array[new.driver_id]
        and not exists (select 1 from instruction_acks a where a.instruction_id = i.id);
      insert into instructions (company_id, body, targets, created_by, created_name, job_id)
      values (new.company_id, left(what || '：' || case when new.kind = 'emergency' then '【緊急】' else '' end || job_when(new) || site || '（' || new.title || '）', 1000),
              array[new.driver_id], me, (select display_name from members where user_id = me), new.id);
    end if;
  end if;
  exception when others then raise warning 'job_notice: %', sqlerrm;
  end;
  return new;
end $$;
drop trigger if exists jobs_notice on jobs;
create trigger jobs_notice after update of status, driver_id, vehicle_id, window_start, window_end, title, equipment_id on jobs
  for each row execute function job_notice();

-- Has the assigned driver seen the latest notice? null = none was sent.
create or replace function job_seen(p_job uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('sent_at', i.created_at, 'seen_at', a.acked_at)
  from jobs j join instructions i on i.job_id = j.id and i.targets = array[j.driver_id]
  left join instruction_acks a on a.instruction_id = i.id and a.user_id = j.driver_id
  where j.id = p_job and j.company_id = my_company() and is_manager()
  order by i.created_at desc limit 1 $$;

-- 一斉指示 lists only what the office wrote; visit notices are shown on the visit.
create or replace function instruction_list(p_days int default 30) returns table (id uuid, body text, created_at timestamptz,
  created_name text, total int, acked int, acks jsonb, waiting jsonb)
language sql stable security definer set search_path = public as $$
  with i as (select * from instructions where company_id = my_company() and is_manager() and job_id is null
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

-- Change what, which machine or when. The van stays; a clash with its other visits is reported, not refused.
create or replace function update_job(p_job uuid, p_title text, p_window_start timestamptz default null, p_window_end timestamptz default null,
                                      p_equipment uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j jobs; today date := (now() at time zone 'Asia/Tokyo')::date; moved boolean; clash jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into j from jobs where id = p_job and company_id = my_company() for update;
  if j.id is null then raise exception '作業が見つかりません'; end if;
  if j.status not in ('open', 'assigned') then raise exception '到着後の作業は変更できません'; end if;
  if coalesce(btrim(p_title), '') = '' then raise exception '内容を入力してください'; end if;
  if p_equipment is not null and not exists (select 1 from equipment e where e.id = p_equipment and e.location_id = j.location_id) then
    raise exception 'この現場の機器ではありません'; end if;
  if p_window_start is null then p_window_start := j.window_start; p_window_end := j.window_end; end if;
  if p_window_end is not null and p_window_end <= p_window_start then raise exception '訪問時間の終わりは始まりより後にしてください'; end if;
  moved := p_window_start is distinct from j.window_start or p_window_end is distinct from j.window_end;
  if moved and (p_window_start at time zone 'Asia/Tokyo')::date < today then raise exception '過去の日付には変更できません'; end if;
  update jobs set title = btrim(p_title), equipment_id = p_equipment, window_start = p_window_start, window_end = p_window_end,
    -- the promise moves with the visit, except an emergency's four hours
    due_at = case when moved and j.kind <> 'emergency' then coalesce(p_window_end, p_window_start) else due_at end,
    priority = case when moved and j.kind <> 'emergency' then 'scheduled' else priority end
  where id = j.id returning * into j;
  if j.vehicle_id is not null and j.window_start is not null then
    select jsonb_agg(jsonb_build_object('site', l.name, 'start', o.window_start, 'end', o.window_end) order by o.window_start) into clash
    from jobs o join locations l on l.id = o.location_id
    where o.company_id = j.company_id and (o.vehicle_id = j.vehicle_id or o.driver_id = j.driver_id) and o.id <> j.id and o.status in ('assigned', 'on_site')
      and tstzrange(o.window_start, coalesce(o.window_end, o.window_start + interval '1 hour')) && tstzrange(j.window_start, coalesce(j.window_end, j.window_start + interval '1 hour'))
      and o.window_start is not null;
  end if;
  return jsonb_build_object('day', case when job_on(j, today) then today else job_day(j) end, 'clash', coalesce(clash, '[]'));
end $$;

-- One personal code per name. All or nothing, so a list is never half done.
create or replace function create_invites(p_names text[]) returns table (name text, code text)
language plpgsql security definer set search_path = public as $$
declare n text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if coalesce(cardinality(p_names), 0) = 0 then raise exception '氏名を入力してください'; end if;
  if cardinality(p_names) > 50 then raise exception '一度に招待できるのは50人までです'; end if;
  foreach n in array p_names loop
    if length(btrim(coalesce(n, ''))) < 2 then raise exception '氏名は2文字以上で入力してください：%', coalesce(n, ''); end if;
    name := btrim(n); code := create_invite(name); return next;
  end loop;
end $$;

revoke all on function job_on(jobs, date), my_jobs(date), day_jobs(date, timestamptz) from public, anon;
grant execute on function job_on(jobs, date), my_jobs(date), day_jobs(date, timestamptz) to authenticated;
revoke all on function job_when(jobs), job_notice(), job_seen(uuid), update_job(uuid, text, timestamptz, timestamptz, uuid), create_invites(text[]) from public, anon, authenticated;
grant execute on function job_seen(uuid), update_job(uuid, text, timestamptz, timestamptz, uuid), create_invites(text[]) to authenticated;
