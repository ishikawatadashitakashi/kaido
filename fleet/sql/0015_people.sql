-- Round 12b: analysis by person, not by van. Technicians move between vans, and the company manages people.
create or replace function service_stats(p_from date, p_to date)
returns jsonb language sql stable security invoker set search_path = public, extensions as $$
  with j as (
    select j.*, v.name van, v.ink from jobs j left join vehicles v on v.id = j.vehicle_id
    where j.company_id = my_company() and job_day(j) between p_from and p_to and j.status in ('done', 'parts')
  ), em as (
    select extract(epoch from arrived_at - created_at) / 60 m from j where kind = 'emergency' and arrived_at is not null
  ), dp as (
    -- the same split per person: a technician may drive different vans on different days
    select dr.driver_id, sum(extract(epoch from coalesce(dr.ended_at, dr.started_at) - dr.started_at))
             - coalesce((select sum(extract(epoch from s.left_at - s.arrived_at)) from stops s where s.driver_id = dr.driver_id and s.left_at is not null
                          and (s.arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to), 0) drive_s
    from drives dr where dr.company_id = my_company() and (dr.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    group by dr.driver_id
  ), sp as (
    select driver_id, count(*) n from speed_events where company_id = my_company()
      and (started_at at time zone 'Asia/Tokyo')::date between p_from and p_to group by driver_id
  ), d as (
    -- time moving = time out minus time parked
    select dr.vehicle_id, sum(extract(epoch from coalesce(dr.ended_at, dr.started_at) - dr.started_at))
             - coalesce((select sum(extract(epoch from s.left_at - s.arrived_at)) from stops s where s.vehicle_id = dr.vehicle_id and s.left_at is not null
                          and (s.arrived_at at time zone 'Asia/Tokyo')::date between p_from and p_to), 0) drive_s
    from drives dr where dr.company_id = my_company() and (dr.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to
    group by dr.vehicle_id
  )
  select jsonb_build_object(
    'jobs', (select count(*) from j),
    'on_time_pct', (select round(100.0 * count(*) filter (where arrived_at <= coalesce(window_end, due_at, arrived_at)) / nullif(count(*), 0)) from j),
    'ftf_pct', (select round(100.0 * count(*) filter (where status = 'done') / nullif(count(*), 0)) from j where kind in ('repair', 'emergency') and follow_of is null),
    'emergencies', (select count(*) from em),
    'em_median_min', (select round(percentile_cont(0.5) within group (order by m)) from em),
    'em_within_2h_pct', (select round(100.0 * count(*) filter (where m <= 120) / nullif(count(*), 0)) from em),
    'avg_site_min', (select round(avg(extract(epoch from finished_at - arrived_at) / 60)) from j),
    'by_kind', (select jsonb_object_agg(k, n) from (select job_kind_ja(kind) k, count(*) n from j group by kind) q),
    'by_van', (select coalesce(jsonb_agg(x order by x->>'van'), '[]') from (
        select jsonb_build_object('van', j.van, 'ink', j.ink, 'jobs', count(*),
          'site_h', round(sum(extract(epoch from finished_at - arrived_at)) / 3600.0, 1),
          'drive_h', round(max(d.drive_s) / 3600.0, 1),
          'on_time_pct', round(100.0 * count(*) filter (where arrived_at <= coalesce(window_end, due_at, arrived_at)) / count(*))) x
        from j left join d on d.vehicle_id = j.vehicle_id where j.vehicle_id is not null group by j.vehicle_id, j.van, j.ink) q),
    'by_person', (select coalesce(jsonb_agg(x order by x->>'name'), '[]') from (
        select jsonb_build_object('driver_id', j.driver_id, 'name', coalesce(m.display_name, '—'), 'jobs', count(*),
          'vans', (select string_agg(distinct j2.van, '・') from j j2 where j2.driver_id = j.driver_id),
          'site_h', round(sum(extract(epoch from finished_at - arrived_at)) / 3600.0, 1),
          'drive_h', round(max(dp.drive_s) / 3600.0, 1),
          'avg_site_min', round(avg(extract(epoch from finished_at - arrived_at) / 60)),
          'on_time_pct', round(100.0 * count(*) filter (where arrived_at <= coalesce(window_end, due_at, arrived_at)) / count(*)),
          'ftf_pct', round(100.0 * count(*) filter (where kind in ('repair', 'emergency') and follow_of is null and status = 'done')
                         / nullif(count(*) filter (where kind in ('repair', 'emergency') and follow_of is null), 0)),
          'speeding', coalesce(max(sp.n), 0)) x
        from j left join members m on m.user_id = j.driver_id left join dp on dp.driver_id = j.driver_id left join sp on sp.driver_id = j.driver_id
        where j.driver_id is not null group by j.driver_id, m.display_name) q),
    'repeat_sites', (select coalesce(jsonb_agg(x), '[]') from (
        select jsonb_build_object('location_id', l.id, 'site', l.name, 'repairs', count(*)) x
        from j join locations l on l.id = j.location_id where j.kind in ('repair', 'emergency')
        group by l.id, l.name having count(*) >= 2 order by count(*) desc limit 6) q)
  ) $$;
