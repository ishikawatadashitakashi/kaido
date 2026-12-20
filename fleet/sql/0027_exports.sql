-- 0027: 記録簿の控え (round 29)
-- The law asks for the alcohol-check records to be kept for 1 year (this service keeps them).
-- On top of that, a company can keep its own copy every week. Each CSV saved from the 記録簿
-- is logged here, so 今日 can remind the managers when last week has no copy yet,
-- and anyone can see who saved which period and when. This is a company habit, not the law.

create table if not exists record_exports (
  id          bigserial primary key,
  company_id  uuid not null references companies(id) on delete cascade,
  period_from date not null,
  period_to   date not null,
  rows        int  not null check (rows >= 0),   -- rows in the file, as the browser saved it
  server_rows int  not null check (server_rows >= 0),   -- checks in the period, counted here when it was logged
  by_user     uuid not null,
  by_name     text,
  created_at  timestamptz not null default now(),
  check (period_to >= period_from and period_to - period_from <= 400)
);
-- Safe to run again: an earlier draft of this file had no server_rows column.
alter table record_exports add column if not exists server_rows int not null default 0;
create index if not exists record_exports_company on record_exports (company_id, period_to desc);
alter table record_exports enable row level security;
-- No policies: read and written only through the two functions below.
revoke all on record_exports from anon, authenticated;

-- A manager saved a CSV of [p_from, p_to] (JST dates) with p_rows records.
create or replace function log_export(p_from date, p_to date, p_rows int) returns void
language plpgsql security definer set search_path = public as $$
declare c uuid := my_company();
begin
  if c is null or not is_manager() then raise exception '管理者のみ記録できます'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception '期間が正しくありません'; end if;
  -- A period cannot end in the future (Japan time).
  if p_to > (now() at time zone 'Asia/Tokyo')::date then p_to := (now() at time zone 'Asia/Tokyo')::date; end if;
  if p_to < p_from then raise exception '期間が正しくありません'; end if;
  insert into record_exports (company_id, period_from, period_to, rows, server_rows, by_user, by_name)
  values (c, p_from, p_to, greatest(coalesce(p_rows, 0), 0),
          (select count(*) from checks k where k.company_id = c
             and k.checked_at >= (p_from::timestamp at time zone 'Asia/Tokyo')
             and k.checked_at <  ((p_to + 1)::timestamp at time zone 'Asia/Tokyo')),
          auth.uid(), (select display_name from members where user_id = auth.uid()));
end $$;
revoke all on function log_export(date, date, int) from public, anon;
grant execute on function log_export(date, date, int) to authenticated;

-- The latest copy: up to which day the company has its own copy, and the last few saves.
create or replace function last_export() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when not is_manager() then null else jsonb_build_object(
    'covered_to', (select max(period_to) from record_exports where company_id = my_company()),
    -- Last week = the Monday to Sunday before this week, in Japan time.
    'last_week_from', w.mon - 7, 'last_week_to', w.mon - 1,
    -- Done = a saved copy covers last week, the file had every check the server counted,
    -- and no check for last week arrived after that copy (a phone that was offline catches up later).
    'last_week_saved', exists(select 1 from record_exports e where e.company_id = my_company()
                             and e.period_from <= w.mon - 7 and e.period_to >= w.mon - 1),
    'last_week_done', exists(select 1 from record_exports e where e.company_id = my_company()
                             and e.period_from <= w.mon - 7 and e.period_to >= w.mon - 1 and e.rows >= e.server_rows
                             and not exists(select 1 from checks k where k.company_id = e.company_id
                                 and k.checked_at >= ((w.mon - 7)::timestamp at time zone 'Asia/Tokyo')
                                 and k.checked_at <  (w.mon::timestamp at time zone 'Asia/Tokyo')
                                 and k.created_at > e.created_at)
                             -- nor a correction to one of last week's records made after it
                             and not exists(select 1 from check_corrections x join checks k on k.id = x.check_id
                                 where x.company_id = e.company_id
                                 and k.checked_at >= ((w.mon - 7)::timestamp at time zone 'Asia/Tokyo')
                                 and k.checked_at <  (w.mon::timestamp at time zone 'Asia/Tokyo')
                                 and x.corrected_at > e.created_at)),
    'recent', coalesce((select jsonb_agg(x order by x.created_at desc) from (
        select period_from, period_to, rows, server_rows, by_name, created_at from record_exports
        where company_id = my_company() order by created_at desc limit 5) x), '[]'::jsonb)) end
  from (select date_trunc('week', now() at time zone 'Asia/Tokyo')::date as mon) w
$$;
revoke all on function last_export() from public, anon;
grant execute on function last_export() to authenticated;

-- ---------- Tidy grants (found by the SQL test's grant sweep) ----------
-- Postgres lets everyone (PUBLIC, so also anon) run a new function unless it is revoked.
-- These helpers are harmless, but the public page should reach only job_eta and rate_by_token.
do $$ declare f text; begin
  foreach f in array array['job_minutes(text)', 'job_kind_ja(text)', 'job_day(jobs)', 'fresh_password_signin()', 'fleet_url()'] loop
    if to_regprocedure(f) is not null then
      execute format('revoke all on function %s from public, anon', f);
      execute format('grant execute on function %s to authenticated', f);
    end if;
  end loop;
end $$;
