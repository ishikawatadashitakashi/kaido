-- Round 19: 到着予定リンク. A technician or manager shares one link per job; the customer opens it
-- without an account and sees who is coming, the status and a rough arrival time. No map, no location.
-- Safe to run more than once.

alter table jobs add column if not exists share_token text;
alter table jobs add column if not exists shared_at timestamptz;
create unique index if not exists jobs_share_token on jobs (share_token) where share_token is not null;

-- Make (or reuse) the job's link token. Assigned technician or a manager of the same company.
create or replace function share_job(p_job uuid) returns text
language plpgsql security definer set search_path = public as $$
declare j jobs; tok text;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '作業が見つかりません'; end if;
  if not (is_manager() or coalesce(j.driver_id = auth.uid(), false)) then raise exception '担当者か管理者のみ共有できます'; end if;
  if j.status in ('done', 'cancelled') then raise exception '完了した作業は共有できません'; end if;
  tok := coalesce(j.share_token, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''));
  update jobs set share_token = tok, shared_at = coalesce(shared_at, now()) where id = p_job;
  return tok;
end $$;
revoke all on function share_job(uuid) from public, anon;
grant execute on function share_job(uuid) to authenticated;

-- What the customer sees. Public (anon). Never returns coordinates, phone numbers or full names.
create or replace function job_eta(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare j jobs; co text; site text; site_pos geography; van vehicles; tech text;
        here geography; here_t timestamptz; busy_free timestamptz; queue int := 0;
        drive_min int; eta timestamptz; state text;
begin
  if p_token is null or length(p_token) < 32 then return jsonb_build_object('ok', false); end if;
  select * into j from jobs where share_token = p_token;
  if j.id is null or j.status = 'cancelled' or j.shared_at < now() - interval '7 days'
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
revoke all on function job_eta(text) from public;
grant execute on function job_eta(text) to anon, authenticated;
