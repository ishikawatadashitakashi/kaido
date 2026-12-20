-- Kaidō Fleet 0005: days off (休み), any-day board, office depot, daily report approval, per-van insights.
-- Safe to run more than once.

alter table vehicles add column if not exists rest_days smallint[] not null default '{0}'; -- 0 = 日曜 ... 6 = 土曜
alter table daily_reports add column if not exists approved_at timestamptz;
alter table daily_reports add column if not exists approved_by uuid references members (user_id);

-- The board for any day (the dashboard's day picker). rest = the van's day off and nobody checked in.
create or replace function day_board(p_day date)
returns table (vehicle_id uuid, vehicle text, plate text, ink text, locked_reason text,
               driver_id uuid, driver text, pre_at timestamptz, pre_alcohol numeric, inspection_ok boolean,
               post_at timestamptz, post_alcohol numeric, distance_m_today numeric, rest boolean,
               report_id uuid, stop_count int, out_at timestamptz, back_at timestamptz,
               submitted_at timestamptz, approved_at timestamptz, note text)
language sql stable security invoker set search_path = public as $$
  select v.id, v.name, v.plate, v.ink, v.locked_reason,
         pre.driver_id, m.display_name,
         pre.checked_at, pre.alcohol_mg_per_l, pre.inspection_ok,
         post.checked_at, post.alcohol_mg_per_l,
         (select coalesce(sum(distance_m),0) from drives d where d.vehicle_id = v.id
            and (d.started_at at time zone 'Asia/Tokyo')::date = p_day),
         pre.checked_at is null and extract(dow from p_day)::smallint = any(v.rest_days),
         r.id, r.stop_count, r.out_at, r.back_at, r.submitted_at, r.approved_at, r.note
  from vehicles v
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'pre'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) pre on true
  left join lateral (select * from checks c where c.vehicle_id = v.id and c.kind = 'post'
    and (c.checked_at at time zone 'Asia/Tokyo')::date = p_day order by checked_at desc limit 1) post on true
  left join lateral (select * from daily_reports dr where dr.vehicle_id = v.id and dr.day = p_day
    order by submitted_at desc nulls last limit 1) r on true
  left join members m on m.user_id = pre.driver_id
  order by v.name
$$;

-- The office depot as [lon, lat], for centring the map.
create or replace function my_depot() returns json
language sql stable security invoker set search_path = public, extensions as $$
  select json_build_array(st_x(o.depot::geometry), st_y(o.depot::geometry))
  from members m join offices o on o.id = m.office_id
  where m.user_id = auth.uid() and o.depot is not null
$$;

-- A manager approves (確認) a submitted daily report.
create or replace function approve_report(report_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  update daily_reports set approved_at = now(), approved_by = auth.uid()
  where id = report_id and company_id = my_company() and submitted_at is not null;
end $$;

-- Per-van figures for a period: the start of route learning.
create or replace function van_stats(p_from date, p_to date)
returns table (vehicle_id uuid, vehicle text, ink text, days int, km numeric, drive_h numeric,
               stops int, stops_per_h numeric, dwell_min numeric, km_per_stop numeric, speeding int)
language sql stable security invoker set search_path = public as $$
  with d as (
    select vehicle_id, count(distinct (started_at at time zone 'Asia/Tokyo')::date) days,
           sum(distance_m) / 1000 km
    from drives where (started_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1),
  s as (
    select vehicle_id, count(*) n,
           avg(extract(epoch from (left_at - arrived_at)) / 60) dwell,
           sum(extract(epoch from (left_at - arrived_at))) / 3600 park_h
    from stops where location_id is not null and (arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1),
  w as (
    select vehicle_id, sum(extract(epoch from (back_at - out_at))) / 3600 shift_h
    from daily_reports where day between p_from and p_to group by 1),
  sp as (
    select vehicle_id, count(*) n from speed_events
    where (started_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by 1)
  select v.id, v.name, v.ink, coalesce(d.days,0)::int, round(coalesce(d.km,0),1),
         round(greatest(coalesce(w.shift_h,0) - coalesce(s.park_h,0), 0), 1),
         coalesce(s.n,0)::int,
         round(coalesce(s.n,0) / nullif(w.shift_h,0), 2),
         round(coalesce(s.dwell,0), 1),
         round(coalesce(d.km,0) / nullif(s.n,0), 2),
         coalesce(sp.n,0)::int
  from vehicles v
  left join d on d.vehicle_id = v.id left join s on s.vehicle_id = v.id
  left join w on w.vehicle_id = v.id left join sp on sp.vehicle_id = v.id
  order by v.name
$$;

grant execute on function day_board(date), my_depot(), approve_report(uuid), van_stats(date, date) to authenticated;
