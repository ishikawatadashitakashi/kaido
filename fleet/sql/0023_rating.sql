-- Round 21: お客様の評価. When the customer signs the 作業報告 on the technician's phone, they can tap
-- one of 満足 / ふつう / 不満. Managers see the share and every 不満 visit on 分析. Safe to run more than once.

alter table jobs add column if not exists rating smallint;
alter table jobs drop constraint if exists jobs_rating;
alter table jobs add constraint jobs_rating check (rating is null or rating between 1 and 3);  -- 3 満足, 2 ふつう, 1 不満
alter table jobs add column if not exists rated_at timestamptz;

-- The assigned technician (or a manager) saves it once the job is reported. It can be changed for 1 hour.
create or replace function rate_job(p_job uuid, p_rating int) returns void
language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  select * into j from jobs where id = p_job and company_id = my_company();
  if j.id is null then raise exception '作業が見つかりません'; end if;
  if not (is_manager() or j.driver_id = auth.uid()) then raise exception '担当者か管理者のみ記録できます'; end if;
  if p_rating is null or p_rating not between 1 and 3 then raise exception '評価を選んでください'; end if;
  if j.rated_at is not null and j.rated_at < now() - interval '1 hour' then raise exception '評価は記録済みです'; end if;
  update jobs set rating = p_rating, rated_at = now() where id = p_job;
end $$;
revoke all on function rate_job(uuid, int) from public, anon;
grant execute on function rate_job(uuid, int) to authenticated;

-- 分析: share of each answer and the 不満 visits (newest first), for the date range in Tokyo days.
create or replace function rating_stats(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare co uuid := my_company(); out jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select jsonb_build_object(
    'n', count(*), 'good', count(*) filter (where rating = 3), 'ok', count(*) filter (where rating = 2), 'bad', count(*) filter (where rating = 1),
    'asked', (select count(*) from jobs jj where jj.company_id = co and jj.status = 'done'
               and (jj.finished_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
    'low', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
        select jsonb_build_object('job', jj.id, 'site', l.name, 'at', jj.finished_at, 'kind', job_kind_ja(jj.kind),
                                  'tech', m.display_name, 'note', jj.result_note) x
          from jobs jj join locations l on l.id = jj.location_id left join members m on m.user_id = jj.driver_id
         where jj.company_id = co and jj.rating = 1 and (jj.finished_at at time zone 'Asia/Tokyo')::date between p_from and p_to
         order by jj.finished_at desc limit 10) q), '[]'))
  into out
  from jobs where company_id = co and rating is not null and (finished_at at time zone 'Asia/Tokyo')::date between p_from and p_to;
  return out;
end $$;
revoke all on function rating_stats(date, date) from public, anon;
grant execute on function rating_stats(date, date) to authenticated;
