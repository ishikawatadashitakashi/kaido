-- Round 33: 勤務時間の目安 without the lunch break counted as work.
-- hours_month (0019) took the whole time from a day's first record to its last as work, so an ordinary
-- 8:30-18:00 day showed 1.5 h of overtime and a full month could show "45 h" to people who had about 10 h.
-- Now the legal minimum break (労働基準法34条: over 6 h of work = 45 min, over 8 h = 1 h) comes off each day.
-- The result also gives the untouched span (span_h) and the break taken off (break_h), warns at 360 h a year,
-- leaves out any day over 16 h (a visit or drive closed days late; the app ends stale shifts at the same limit)
-- and says how many (days_left_out), and keeps a person who left during the month on that month's list. Safe to run more than once.

-- The least break that makes a day of h hours (first record to last) legal; no jump at the limits.
create or replace function legal_break_h(h numeric) returns numeric language sql immutable set search_path = public as $$
  select case when h <= 6 then 0 when h <= 8.75 then least(0.75, h - 6) else least(1, h - 8) end $$;
revoke all on function legal_break_h(numeric) from public, anon, authenticated;

drop function if exists hours_month(date);
create function hours_month(p_month date default (now() at time zone 'Asia/Tokyo')::date)
returns table (user_id uuid, name text, days int, drive_h numeric, site_h numeric, work_h numeric, over_h numeric,
  over_year_h numeric, warn text, span_h numeric, break_h numeric, days_left_out int)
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
  sp as (select uid, dd, extract(epoch from max(t1) - min(t0)) / 3600 h from ev, b
          where dd >= b.y0 and dd < b.m1 group by uid, dd),
  bad as (select uid, dd from sp where h > 16),  -- the end was recorded late or not at all: not a working day we can count
  dy as (select uid, dd, h, legal_break_h(h) br from sp where h <= 16),
  lo as (select uid, count(*) n from bad, b where dd >= b.m0 group by uid),
  mo as (select uid, count(*) days, sum(h) span_h, sum(br) break_h, sum(h - br) work_h, sum(greatest(h - br - 8, 0)) over_h
         from dy, b where dd >= b.m0 group by uid),
  yr as (select uid, sum(greatest(h - br - 8, 0)) over_y from dy group by uid),
  dv as (select d.driver_id uid, sum(extract(epoch from coalesce(d.ended_at, d.started_at) - d.started_at)
                 - coalesce((select sum(extract(epoch from s.left_at - s.arrived_at)) from stops s
                             where s.drive_id = d.id and s.left_at is not null), 0)) / 3600 h
         from drives d, b where d.company_id = my_company() and (d.started_at at time zone 'Asia/Tokyo')::date >= b.m0
           and (d.started_at at time zone 'Asia/Tokyo')::date < b.m1
           and not exists (select 1 from bad x where x.uid = d.driver_id and x.dd = (d.started_at at time zone 'Asia/Tokyo')::date) group by 1),
  st as (select j.driver_id uid, sum(extract(epoch from j.finished_at - j.arrived_at)) / 3600 h
         from jobs j, b where j.company_id = my_company() and j.finished_at is not null and j.arrived_at is not null
           and (j.arrived_at at time zone 'Asia/Tokyo')::date >= b.m0 and (j.arrived_at at time zone 'Asia/Tokyo')::date < b.m1
           and not exists (select 1 from bad x where x.uid = j.driver_id and x.dd = (j.arrived_at at time zone 'Asia/Tokyo')::date) group by 1)
  select m.user_id, m.display_name, coalesce(mo.days, 0)::int, round(coalesce(dv.h, 0), 1), round(coalesce(st.h, 0), 1),
         round(coalesce(mo.work_h, 0), 1), round(coalesce(mo.over_h, 0), 1), round(coalesce(yr.over_y, 0), 1),
         case when coalesce(yr.over_y, 0) >= 720 then '年720時間を超えています（目安）'
              when coalesce(mo.over_h, 0) >= 45 then '月45時間を超えています（目安）'
              when coalesce(yr.over_y, 0) >= 360 then '年360時間を超えています（目安）'
              when coalesce(mo.over_h, 0) >= 36 then '月45時間に近づいています（目安）' end,
         round(coalesce(mo.span_h, 0), 1), round(coalesce(mo.break_h, 0), 1), coalesce(lo.n, 0)::int
  from members m left join mo on mo.uid = m.user_id left join yr on yr.uid = m.user_id
  left join dv on dv.uid = m.user_id left join st on st.uid = m.user_id left join lo on lo.uid = m.user_id
  where m.company_id = my_company() and (m.active is not false or coalesce(mo.days, 0) + coalesce(lo.n, 0) > 0) and (is_manager() or m.user_id = auth.uid())
  order by coalesce(mo.over_h, 0) desc, m.display_name;
$$;
revoke all on function hours_month(date) from public, anon;
grant execute on function hours_month(date) to authenticated;
