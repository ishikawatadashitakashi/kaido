-- Kaidō Fleet 0020 (round 15, app side): my_jobs also returns the machine's history and the report files.
-- Safe to run more than once.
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
    and job_day(j) = p_day and j.status <> 'cancelled'
$$;
