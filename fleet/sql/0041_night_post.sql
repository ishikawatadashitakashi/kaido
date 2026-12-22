-- 0041: a night shift's 運転後チェック belongs to the night it ends, not to the new day.
-- Before: work from 22:30, 運転後チェック at 0:40 -> the night showed 運転後 missing and the office got a false alert.

-- The 運転後チェック that closes the 運転前チェック at p_pre: any later one the same day (as before), or one after midnight if
-- there is no new 運転前チェック in between and it is before 5:00 or within 2 hours of the end of that shift's drive.
-- (The app sends the check just before the drive's end, so a drive still open counts as ending at the check.)
-- So a check that was forgotten and done the next morning still counts as missing.
create or replace function shift_post(p_driver uuid, p_pre timestamptz) returns timestamptz
language sql stable security invoker set search_path = public as $$
  with k as (select (p_pre at time zone 'Asia/Tokyo')::date d)
  select coalesce(
    (select max(p.checked_at) from checks p, k where p.driver_id = p_driver and p.kind = 'post' and p.checked_at > p_pre
       and p.checked_at < ((k.d + 1)::timestamp at time zone 'Asia/Tokyo')),
    (select min(p.checked_at) from checks p, k where p.driver_id = p_driver and p.kind = 'post'
       and p.checked_at >= ((k.d + 1)::timestamp at time zone 'Asia/Tokyo') and p.checked_at < ((k.d + 2)::timestamp at time zone 'Asia/Tokyo')
       and not exists (select 1 from checks q where q.driver_id = p_driver and q.kind = 'pre' and q.checked_at > p_pre and q.checked_at < p.checked_at)
       and (p.checked_at < ((k.d + 1 + time '05:00') at time zone 'Asia/Tokyo')
            or exists (select 1 from drives r where r.driver_id = p_driver and r.started_at >= p_pre and r.started_at < p.checked_at
                       and coalesce(r.ended_at, p.checked_at) >= ((k.d + 1)::timestamp at time zone 'Asia/Tokyo') and p.checked_at <= coalesce(r.ended_at, p.checked_at) + interval '2 hours'))))
$$;
-- When a missing 運転後チェック may be reported: 22:00 as before; for work begun after 22:00, 10 hours later (the app's limit for it).
create or replace function shift_post_due(p_pre timestamptz) returns timestamptz
language sql stable set search_path = public as $$
  select case when (p_pre at time zone 'Asia/Tokyo')::time >= '22:00' then p_pre + interval '10 hours'
              else ((p_pre at time zone 'Asia/Tokyo')::date + time '22:00') at time zone 'Asia/Tokyo' end
$$;
revoke all on function shift_post(uuid, timestamptz), shift_post_due(timestamptz) from public, anon;
grant execute on function shift_post(uuid, timestamptz), shift_post_due(timestamptz) to authenticated;

-- From 0008, with the two rules above.
create or replace function missing_post_checks(p_from date, p_to date)
returns table (check_id uuid, day date, driver_id uuid, driver text, vehicle_id uuid, vehicle text, pre_at timestamptz)
language sql stable security invoker set search_path = public as $$
  select c.id, (c.checked_at at time zone 'Asia/Tokyo')::date, c.driver_id, d.display_name, c.vehicle_id, v.name, c.checked_at
  from checks c join members d on d.user_id = c.driver_id join vehicles v on v.id = c.vehicle_id
  where c.kind = 'pre' and c.alcohol_mg_per_l = 0 and (c.checked_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    and now() > shift_post_due(c.checked_at)
    and shift_post(c.driver_id, c.checked_at) is null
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
    and now() > shift_post_due(c.checked_at)
    and shift_post(c.driver_id, c.checked_at) is null
    and not exists (select 1 from checks q where q.kind = 'pre' and q.driver_id = c.driver_id and q.checked_at > c.checked_at
                    and (q.checked_at at time zone 'Asia/Tokyo')::date = (c.checked_at at time zone 'Asia/Tokyo')::date)
    and not exists (select 1 from alerts a where a.ref_id = c.id and a.kind = 'missing_check');
  get diagnostics n = row_count;
  return n;
end $$;

-- From 0019: post_at and missing use shift_post.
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
                 coalesce(dr.vehicle_id, ck.vehicle_id) vehicle_id, ck.pre_first, ck.pre_last,
                 case when ck.post_last > ck.pre_last then ck.post_last else coalesce(shift_post(ck.driver_id, ck.pre_last), ck.post_last) end post_last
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

-- From 0019: a check after midnight also closes the alert of the night it belongs to.
create or replace function close_missing_on_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare d date := (new.checked_at at time zone 'Asia/Tokyo')::date;
begin
  update alerts a set resolved_at = now() from check_reminders r
  where a.ref_id = r.id and a.kind = 'missing_check' and a.resolved_at is null
    and r.driver_id = new.driver_id and r.kind = new.kind
    and (r.day = d or (new.kind = 'post' and r.day = d - 1
         and shift_post(new.driver_id, (select max(c.checked_at) from checks c where c.driver_id = new.driver_id and c.kind = 'pre'
                                        and (c.checked_at at time zone 'Asia/Tokyo')::date = d - 1)) = new.checked_at));
  return new;
end $$;
