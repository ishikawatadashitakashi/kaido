-- Round 21 (rev. after review): お客様の評価. The customer answers on the 到着予定 page after 完了:
-- 満足 / ふつう / 不満, once, from the link they were sent (no account). The technician's phone does not record
-- it, so nobody but the customer gives the answer. A manager can correct an answer only with a reason, and
-- every correction is kept. Managers see the share and every 不満 visit on 分析. Safe to run more than once.

alter table jobs add column if not exists rating smallint;
alter table jobs drop constraint if exists jobs_rating;
alter table jobs add constraint jobs_rating check (rating is null or rating between 1 and 3);  -- 3 満足, 2 ふつう, 1 不満
alter table jobs add column if not exists rated_at timestamptz;

create table if not exists rating_changes (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies on delete cascade,
  job_id uuid not null references jobs on delete cascade,
  old_rating smallint, new_rating smallint, reason text not null,
  changed_by uuid references members (user_id), changed_name text,
  changed_at timestamptz not null default now()
);
alter table rating_changes enable row level security;
drop policy if exists rating_changes_read on rating_changes;
create policy rating_changes_read on rating_changes for select using (company_id = my_company() and is_manager());
revoke insert, update, delete on rating_changes from anon, authenticated;

-- The earlier version let the technician save it from the phone; that path is gone.
drop function if exists rate_job(uuid, int);

-- The customer, from the 到着予定 link: only after 完了, within 48 hours, and only the first answer counts.
create or replace function rate_by_token(p_token text, p_rating int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  if p_token is null or length(p_token) < 32 or p_rating is null or p_rating not between 1 and 3 then
    return jsonb_build_object('ok', false);
  end if;
  select * into j from jobs where share_token = p_token for update;
  if j.id is null or j.status <> 'done' or j.shared_at < now() - interval '7 days'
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
revoke all on function rate_by_token(text, int) from public;
grant execute on function rate_by_token(text, int) to anon, authenticated;

-- A manager's correction (for example the customer phoned to say they tapped the wrong one). Reason required, logged.
create or replace function correct_rating(p_job uuid, p_rating int, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare j jobs;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into j from jobs where id = p_job and company_id = my_company() for update;
  if j.id is null then raise exception '作業が見つかりません'; end if;
  if p_rating is not null and p_rating not between 1 and 3 then raise exception '評価を選んでください'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception '理由を入力してください'; end if;
  insert into rating_changes (company_id, job_id, old_rating, new_rating, reason, changed_by, changed_name)
  values (j.company_id, j.id, j.rating, p_rating, trim(p_reason), auth.uid(), (select display_name from members where user_id = auth.uid()));
  update jobs set rating = p_rating, rated_at = now() where id = j.id;
end $$;
revoke all on function correct_rating(uuid, int, text) from public, anon;
grant execute on function correct_rating(uuid, int, text) to authenticated;

-- 分析: share of each answer and the 不満 visits (newest first), for the date range in Tokyo days.
-- asked = finished visits whose customer got the link.
create or replace function rating_stats(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare co uuid := my_company(); out jsonb;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select jsonb_build_object(
    'n', count(*), 'good', count(*) filter (where rating = 3), 'ok', count(*) filter (where rating = 2), 'bad', count(*) filter (where rating = 1),
    'asked', (select count(*) from jobs jj where jj.company_id = co and jj.status = 'done' and jj.share_token is not null
               and (jj.finished_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
    -- Answers within 2 minutes of 完了 were likely given in front of the technician; shown apart on 分析.
    'quick', count(*) filter (where rated_at < finished_at + interval '2 minutes'),
    'changed', (select count(*) from rating_changes rc join jobs jj on jj.id = rc.job_id where rc.company_id = co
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
