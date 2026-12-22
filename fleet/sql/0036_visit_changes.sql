-- 0036: change a booked visit, tell the driver when today's work changes, and invite several people at once.
-- Until now 手配する told the office 「iPhoneに通知されます」 but nothing was sent: only managers got a push, for new emergencies.
-- The notice travels as an office instruction, which already reaches the phone and has a 「確認しました」 button.

alter table instructions add column if not exists job_id uuid references jobs on delete cascade;
create index if not exists instructions_job on instructions (job_id, created_at desc) where job_id is not null;

create or replace function job_when(j jobs) returns text language sql stable set search_path = public as $$
  select case when j.window_start is null then ''
    else to_char(j.window_start at time zone 'Asia/Tokyo', 'FMHH24:MI') ||
         coalesce('〜' || to_char(j.window_end at time zone 'Asia/Tokyo', 'FMHH24:MI'), '') || ' ' end $$;

create or replace function job_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); today date := (now() at time zone 'Asia/Tokyo')::date;
        was boolean := old.status = 'assigned' and old.driver_id is not null and job_day(old) = today;
        isn boolean := new.status = 'assigned' and new.driver_id is not null and job_day(new) = today;
        site text; what text;
begin
  -- Only the office changing today's work. The phone shows today only, so later days need no notice.
  if me is null or not is_manager() or not (was or isn) then return new; end if;
  select name into site from locations where id = new.location_id;
  if was and (not isn or old.driver_id <> new.driver_id) and old.driver_id <> me then
    delete from instructions i where i.job_id = new.id and i.targets = array[old.driver_id]
      and not exists (select 1 from instruction_acks a where a.instruction_id = i.id);
    what := case when new.status = 'cancelled' then '作業が取り消されました'
                 when new.status = 'assigned' and job_day(new) <> today then '作業が' || to_char(job_day(new), 'FMMM月FMDD日') || 'に変わりました'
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
    where o.company_id = j.company_id and o.vehicle_id = j.vehicle_id and o.id <> j.id and o.status in ('assigned', 'on_site')
      and tstzrange(o.window_start, coalesce(o.window_end, o.window_start + interval '1 hour')) && tstzrange(j.window_start, coalesce(j.window_end, j.window_start + interval '1 hour'))
      and o.window_start is not null;
  end if;
  return jsonb_build_object('day', job_day(j), 'clash', coalesce(clash, '[]'));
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

revoke all on function job_when(jobs), job_notice(), job_seen(uuid), update_job(uuid, text, timestamptz, timestamptz, uuid), create_invites(text[]) from public, anon, authenticated;
grant execute on function job_seen(uuid), update_job(uuid, text, timestamptz, timestamptz, uuid), create_invites(text[]) to authenticated;
