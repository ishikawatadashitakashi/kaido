-- Round 8: the route suggestion shows the day's stops in the order they were driven, so the page can number them
-- and show which ones the suggested order moves.
create or replace function route_plan_detail(p_vehicle uuid, p_day date) returns json
language sql stable security invoker set search_path = public, extensions as $$
  select json_build_object(
    'actual', (select json_agg(st_asgeojson(d.route::geometry)::json) from drives d
               where d.vehicle_id = p_vehicle and (d.started_at at time zone 'Asia/Tokyo')::date = p_day and d.route is not null),
    'best', st_asgeojson(rp.best_route::geometry)::json,
    'stops', (select json_agg(json_build_array(st_x(s.position::geometry), st_y(s.position::geometry), coalesce(l.name, '')) order by s.arrived_at)
              from stops s left join locations l on l.id = s.location_id
              where s.vehicle_id = p_vehicle and (s.arrived_at at time zone 'Asia/Tokyo')::date = p_day),
    'actual_m', rp.actual_m, 'best_m', rp.best_m)
  from route_plans rp where rp.vehicle_id = p_vehicle and rp.day = p_day
$$;
grant execute on function route_plan_detail(uuid, date) to authenticated;
