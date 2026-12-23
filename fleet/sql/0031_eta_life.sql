-- Round 33: the 到着予定 link lives as long as the visit needs it.
-- Before, it died 7 days after it was first made, even for a visit booked two weeks ahead, and pressing
-- 「到着予定を送る」 again copied the same dead link. Now every share renews it, and the 7 days run from
-- the later of the last share and the end of the visit window. 48 hours after 完了 stays as it was.
-- Same functions as 0021 and 0023 otherwise; grants carry over. Safe to run more than once.

create or replace function share_job(p_job uuid) returns text
language plpgsql security definer set search_path = public as $$
declare j jobs; tok text;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '作業が見つかりません'; end if;
  if not (is_manager() or coalesce(j.driver_id = auth.uid(), false)) then raise exception '担当者か管理者のみ共有できます'; end if;
  if j.status in ('done', 'cancelled') then raise exception '完了した作業は共有できません'; end if;
  tok := coalesce(j.share_token, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''));
  update jobs set share_token = tok, shared_at = now() where id = p_job;
  return tok;
end $$;

create or replace function job_eta(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare j jobs; co text; site text; site_pos geography; van vehicles; tech text;
        here geography; here_t timestamptz; busy_free timestamptz; queue int := 0;
        drive_min int; eta timestamptz; state text;
begin
  if p_token is null or length(p_token) < 32 then return jsonb_build_object('ok', false); end if;
  select * into j from jobs where share_token = p_token;
  if j.id is null or j.status = 'cancelled' or greatest(j.shared_at, j.window_end) < now() - interval '7 days'
     or (j.status = 'done' and j.finished_at < now() - interval '48 hours') then
    return jsonb_build_object('ok', false);
  end if;
  select name into co from companies where id = j.company_id;
  select name, position into site, site_pos from locations where id = j.location_id;
  select * into van from vehicles where id = j.vehicle_id;
  -- Family name only: the part before a half- or full-width space. No space, no name (担当者).
  select case when display_name ~ '[ 　]' then nullif(trim(regexp_replace(display_name, '[ 　].*$', '')), '') end
    into tech from members where user_id = j.driver_id;

  state := case j.status when 'open' then 'arranging' when 'parts' then 'parts' when 'on_site' then 'on_site'
                         when 'done' then 'done' else 'scheduled' end;
  if j.status = 'assigned' and van.id is not null then
    -- Where the van is now (only if it moved in the last 30 minutes).
    select p.position, p.t into here, here_t from drive_points p join drives d on d.id = p.drive_id
     where d.vehicle_id = van.id and p.t > now() - interval '30 minutes' order by p.t desc limit 1;
    -- Still working at another site?
    select greatest(now(), jj.arrived_at + make_interval(mins => job_minutes(jj.kind))) into busy_free
      from jobs jj where jj.vehicle_id = van.id and jj.status = 'on_site' and jj.id <> j.id order by jj.arrived_at desc limit 1;
    -- Visits planned before this one today.
    select count(*) into queue from jobs jj where jj.vehicle_id = van.id and jj.status = 'assigned' and jj.id <> j.id
       and job_day(jj) = job_day(j) and coalesce(jj.window_start, jj.created_at) < coalesce(j.window_start, j.created_at);
    if here is not null and queue = 0 then
      -- Same rule as nearby_vans: ~1.35 x straight line at ~18 km/h, at least 4 minutes.
      drive_min := greatest(4, round(st_distance(here, site_pos) * 1.35 / 1000.0 / 18 * 60));
      eta := coalesce(busy_free, now()) + make_interval(mins => drive_min);
      if j.window_start is not null and eta < j.window_start then eta := j.window_start; end if;
      state := case when busy_free is null then 'on_the_way' else 'next' end;
    end if;
  end if;

  return jsonb_build_object(
    'ok', true, 'company', co, 'site', site, 'kind', job_kind_ja(j.kind),
    'state', state, 'tech', tech, 'vehicle', van.name,
    'window_start', j.window_start, 'window_end', j.window_end,
    -- Rounded up to 5 minutes so it reads as an estimate.
    'eta', case when eta is null then null else to_timestamp(ceil(extract(epoch from eta) / 300) * 300) end,
    'arrived_at', j.arrived_at, 'finished_at', j.finished_at, 'checked_at', now(),
    -- After 完了 the page asks for one answer (0023); read through jsonb so this file runs on its own too.
    'rated', (to_jsonb(j) ->> 'rating') is not null);
end $$;

create or replace function rate_by_token(p_token text, p_rating int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  if p_token is null or length(p_token) < 32 or p_rating is null or p_rating not between 1 and 3 then
    return jsonb_build_object('ok', false);
  end if;
  select * into j from jobs where share_token = p_token for update;
  if j.id is null or j.status <> 'done' or greatest(j.shared_at, j.window_end) < now() - interval '7 days'
     or j.finished_at < now() - interval '48 hours' then
    return jsonb_build_object('ok', false);
  end if;
  -- Only from the customer's own browser: a signed-in staff session (the technician's or a manager's) can't answer.
  if auth.uid() is not null then return jsonb_build_object('ok', false, 'staff', true);
  end if;
  if j.rating is not null then return jsonb_build_object('ok', true, 'already', true); end if;
  update jobs set rating = p_rating, rated_at = now() where id = j.id;
  return jsonb_build_object('ok', true);
end $$;
