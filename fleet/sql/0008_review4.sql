-- Kaidō Fleet 0008: the confirmation is a live act. The manager records how they saw the driver (never copied
-- from the driver's entry), nobody confirms their own check, the minutes between check and confirmation are
-- kept, and anything over 30 minutes is a 事後確認. Missing post-drive checks follow the driver, not the van.
-- Internal functions are closed to the app. Safe to run more than once.

alter table checks add column if not exists confirm_delay_min int
  generated always as ((extract(epoch from (confirmed_at - checked_at)) / 60)::int) stored;

drop function if exists confirm_check(uuid, text, boolean);
create or replace function confirm_check(check_id uuid, instruction_text text, p_method check_method, unlock boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare ch checks;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_method is null then raise exception '確認の方法（対面・ビデオ通話・電話）を選んでください'; end if;
  select * into ch from checks where id = check_id and company_id = my_company();
  if ch.id is null then raise exception '見つかりません'; end if;
  if ch.driver_id = auth.uid() then raise exception '自分のチェックは確認できません。副安全運転管理者か補助者に確認してもらってください'; end if;
  if ch.confirmed_at is not null then raise exception 'すでに確認済みです'; end if;
  perform set_config('fleet.confirming', 'on', true);
  update checks set confirmed_by = auth.uid(), confirmed_at = now(), instruction = nullif(instruction_text, ''),
         confirmed_role = confirmer_role(auth.uid(), (now() at time zone 'Asia/Tokyo')::date),
         confirmed_name = (select display_name from members where user_id = auth.uid()),
         confirm_method = p_method
  where id = check_id;
  update alerts set resolved_at = now(), resolved_by = auth.uid() where ref_id = check_id and resolved_at is null;
  if unlock then update vehicles set locked_reason = null, locked_at = null where id = ch.vehicle_id; end if;
end $$;

-- Many clean checks at once, only while they are fresh (under 30 minutes) and with the method the manager used.
drop function if exists confirm_checks(uuid[], check_method);
create or replace function confirm_checks(ids uuid[], p_method check_method) returns int
language plpgsql security definer set search_path = public as $$
declare n int; nm text; rl text;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if p_method is null then raise exception '確認の方法（対面・ビデオ通話・電話）を選んでください'; end if;
  select display_name into nm from members where user_id = auth.uid();
  rl := confirmer_role(auth.uid(), (now() at time zone 'Asia/Tokyo')::date);
  perform set_config('fleet.confirming', 'on', true);
  update checks c set confirmed_by = auth.uid(), confirmed_at = now(), confirmed_role = rl, confirmed_name = nm, confirm_method = p_method
  where c.id = any(ids) and c.company_id = my_company() and c.confirmed_at is null and c.driver_id <> auth.uid()
    and c.checked_at > now() - interval '30 minutes'
    and c.alcohol_mg_per_l = 0 and c.feeling_ok and c.inspection_ok;
  get diagnostics n = row_count;
  return n;
end $$;

drop function if exists pending_checks(date, date);
create or replace function pending_checks(p_from date, p_to date)
returns table (id uuid, checked_at timestamptz, kind check_kind, driver text, vehicle text, ink text,
               method check_method, alcohol_mg_per_l numeric, feeling_ok boolean, inspection_ok boolean,
               note text, flagged boolean, age_min int, own boolean)
language sql stable security invoker set search_path = public as $$
  select c.id, c.checked_at, c.kind, d.display_name, v.name, v.ink, c.method, c.alcohol_mg_per_l,
         c.feeling_ok, c.inspection_ok, c.inspection->>'note',
         c.alcohol_mg_per_l > 0 or not c.feeling_ok or not c.inspection_ok,
         (extract(epoch from now() - c.checked_at) / 60)::int, c.driver_id = auth.uid()
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.confirmed_at is null and (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
  order by c.checked_at
$$;

drop function if exists resolve_alert(uuid, text);
create or replace function resolve_alert(alert_id uuid, note text, p_method check_method default null) returns void
language plpgsql security definer set search_path = public as $$
declare a alerts;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into a from alerts where id = alert_id and company_id = my_company();
  if a.id is null then raise exception '見つかりません'; end if;
  if a.kind in ('alcohol','inspection') then
    perform confirm_check(a.ref_id, note, p_method, false);
  else
    update alerts set resolved_at = now(), resolved_by = auth.uid() where id = alert_id;
    if a.kind = 'speeding' then update speed_events set coaching_note = note where id = a.ref_id; end if;
  end if;
end $$;

drop function if exists record_book(date);
create or replace function record_book(p_month date)
returns table (id uuid, checked_at timestamptz, kind check_kind, driver text, vehicle text, plate text,
               method check_method, detector text, alcohol_mg_per_l numeric, feeling_ok boolean, inspection_ok boolean,
               confirmed_name text, confirmed_role text, confirm_method check_method, confirmed_at timestamptz,
               confirm_delay_min int, late_confirm boolean, instruction text, sent_late boolean, corrections json)
language sql stable security invoker set search_path = public as $$
  select c.id, c.checked_at, c.kind, d.display_name, v.name, v.plate, c.method,
         coalesce(t.name || coalesce('（' || t.serial || '）', ''), c.detector_model),
         c.alcohol_mg_per_l, c.feeling_ok, c.inspection_ok,
         c.confirmed_name, c.confirmed_role, c.confirm_method, c.confirmed_at,
         c.confirm_delay_min, c.confirm_delay_min > 30, c.instruction, c.sent_late,
         (select json_agg(json_build_object('field', k.field, 'old', k.old_value, 'new', k.new_value, 'reason', k.reason,
                                            'by', k.corrected_name, 'at', k.corrected_at) order by k.corrected_at)
          from check_corrections k where k.check_id = c.id)
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  left join detectors t on t.id = c.detector_id
  where c.checked_at >= (date_trunc('month', p_month) at time zone 'Asia/Tokyo')
    and c.checked_at < ((date_trunc('month', p_month) + interval '1 month') at time zone 'Asia/Tokyo')
  order by c.checked_at
$$;

-- Missing post-drive checks: the driver's last pre-drive check of the day with no post-drive check by that
-- driver after it, on any van (van swaps and split shifts are fine).
create or replace function missing_post_checks(p_from date, p_to date)
returns table (check_id uuid, day date, driver_id uuid, driver text, vehicle_id uuid, vehicle text, pre_at timestamptz)
language sql stable security invoker set search_path = public as $$
  select c.id, (c.checked_at at time zone 'Asia/Tokyo')::date, c.driver_id, d.display_name, c.vehicle_id, v.name, c.checked_at
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.kind = 'pre' and c.alcohol_mg_per_l = 0 and (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    and now() > (((c.checked_at at time zone 'Asia/Tokyo')::date + time '22:00') at time zone 'Asia/Tokyo')
    and not exists (select 1 from checks p where p.kind = 'post' and p.driver_id = c.driver_id and p.checked_at > c.checked_at
                    and (p.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
    and not exists (select 1 from checks q where q.kind = 'pre' and q.driver_id = c.driver_id and q.checked_at > c.checked_at
                    and (q.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
  order by c.checked_at desc
$$;

create or replace function raise_missing_post_alerts() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is not null and not is_manager() then return 0; end if;
  insert into alerts (company_id, kind, vehicle_id, driver_id, ref_id, title, body)
  select c.company_id, 'missing_check', c.vehicle_id, c.driver_id, c.id,
         format('%s %s 乗車後の確認なし', v.name, d.display_name),
         to_char(c.checked_at at time zone 'Asia/Tokyo', 'FMMM月FMDD日') || 'の乗車後チェックがありません'
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.kind = 'pre' and c.alcohol_mg_per_l = 0 and c.checked_at > now() - interval '7 days'
    and (auth.uid() is null or c.company_id = my_company())
    and now() > (((c.checked_at at time zone 'Asia/Tokyo')::date + time '22:00') at time zone 'Asia/Tokyo')
    and not exists (select 1 from checks p where p.kind = 'post' and p.driver_id = c.driver_id and p.checked_at > c.checked_at
                    and (p.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
    and not exists (select 1 from checks q where q.kind = 'pre' and q.driver_id = c.driver_id and q.checked_at > c.checked_at
                    and (q.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
    and not exists (select 1 from alerts a where a.ref_id = c.id and a.kind = 'missing_check');
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------- Who may call what ----------
-- Nothing is callable without signing in; signed-in users get the app's functions; internal ones stay internal.
-- Only our own functions: anything an extension (PostGIS) put in public is left as it is.
do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e') loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['on_check_insert()', 'checks_frozen()', 'checks_time_guard()', 'raise_due_date_alerts()',
                           'detect_speeding(uuid,integer,integer)', 'detect_stops(uuid,integer)', 'confirmer_role(uuid,date)'] loop
    if to_regprocedure('public.' || f) is not null then
      execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    end if;
  end loop;
end $$;
