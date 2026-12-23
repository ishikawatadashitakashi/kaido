-- Cycle 3: the driver's own days with driving but no 日報 sent, so the app can send them later.
-- The app could only send today's report: one forgotten, or finished after midnight, could never be sent.
-- Same rule as report_inbox (0034): from yesterday back 14 days, 500 m or more. Safe to run more than once.
create or replace function my_open_reports()
returns table (day date, vehicle_id uuid, vehicle text, ink text, out_at timestamptz, back_at timestamptz, distance_m numeric)
language sql stable security definer set search_path = public as $$
  with t as (select (now() at time zone 'Asia/Tokyo')::date as d1),
  driven as (
    select (d.started_at at time zone 'Asia/Tokyo')::date as dday, d.vehicle_id as vid,
           min(d.started_at) as o, max(d.ended_at) as b, sum(d.distance_m) as dist
      from drives d, t
     where d.company_id = my_company() and d.driver_id = auth.uid()
       and d.started_at >= (t.d1 - 14)::timestamp at time zone 'Asia/Tokyo' and d.started_at < t.d1::timestamp at time zone 'Asia/Tokyo'
     group by 1, 2 having sum(d.distance_m) >= 500)
  select w.dday, w.vid, v.name, v.ink, w.o, w.b, w.dist
    from driven w join vehicles v on v.id = w.vid
   where not exists (select 1 from daily_reports r where r.driver_id = auth.uid() and r.vehicle_id = w.vid and r.day = w.dday and r.submitted_at is not null)
   order by w.dday desc, v.name $$;
revoke all on function my_open_reports() from public, anon;
grant execute on function my_open_reports() to authenticated;
