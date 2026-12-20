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
  rows        int  not null check (rows >= 0),
  by_user     uuid not null,
  by_name     text,
  created_at  timestamptz not null default now(),
  check (period_to >= period_from and period_to - period_from <= 400)
);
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
  insert into record_exports (company_id, period_from, period_to, rows, by_user, by_name)
  values (c, p_from, p_to, greatest(coalesce(p_rows, 0), 0), auth.uid(),
          (select display_name from members where user_id = auth.uid()));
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
    'last_week_done', exists(select 1 from record_exports where company_id = my_company()
                             and period_from <= w.mon - 7 and period_to >= w.mon - 1),
    'recent', coalesce((select jsonb_agg(x order by x.created_at desc) from (
        select period_from, period_to, rows, by_name, created_at from record_exports
        where company_id = my_company() order by created_at desc limit 5) x), '[]'::jsonb)) end
  from (select date_trunc('week', now() at time zone 'Asia/Tokyo')::date as mon) w
$$;
revoke all on function last_export() from public, anon;
grant execute on function last_export() to authenticated;
