-- Round 25: LINE WORKS に通知. Many small Japanese firms run their office on LINE WORKS, so each new
-- 対応が必要 alert can also go to one of the company's talk rooms, through LINE WORKS' free
-- 「Incoming Webhook」 app (admin adds the app, invites its bot to the room, issues a URL). No account
-- on our side and no cost. The URL works like a password, so only its last 4 characters are ever shown.
-- URL format per LINE WORKS' Incoming Webhook guide: https://webhook.worksmobile.com/message/{issued id}
-- (check once with a real URL: the official developer page needs JavaScript and was not read directly).
-- Needs pg_net (already on for push). Safe to run more than once.

create table if not exists company_hooks (
  company_id uuid primary key references companies on delete cascade,
  lineworks_url text,
  updated_at timestamptz not null default now(),
  last_status int, last_at timestamptz
);
alter table company_hooks add column if not exists include_names boolean not null default false;
alter table company_hooks add column if not exists last_request bigint;
alter table company_hooks add column if not exists window_start timestamptz;
alter table company_hooks add column if not exists window_n int not null default 0;
alter table company_hooks add column if not exists held int not null default 0;

-- The dashboard's address, in one place (it changes when the site moves to its own domain).
create or replace function fleet_url() returns text language sql stable as $$
  select 'https://ishikawatadashitakashi.github.io/kaido/fleet/'::text;
$$;
alter table company_hooks enable row level security;   -- no policies: only the functions below touch it
revoke all on company_hooks from anon, authenticated;

-- Shown in 設定: whether it is on, and the URL's last 4 characters.
create or replace function lineworks_hook() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  -- last: the HTTP status of the most recent post (pg_net keeps responses for a while), so a broken URL shows.
  select case when not is_manager() then null else coalesce(
    (select jsonb_build_object('on', h.lineworks_url is not null, 'tail', right(h.lineworks_url, 4), 'names', h.include_names,
                               'last', (select r.status_code from net._http_response r where r.id = h.last_request),
                               'last_err', (select r.error_msg from net._http_response r where r.id = h.last_request),
                               'last_at', h.last_at)
       from company_hooks h where h.company_id = my_company()),
    '{"on": false}') end;
$$;
revoke all on function lineworks_hook() from public, anon;
grant execute on function lineworks_hook() to authenticated;

-- Empty or null turns it off.
drop function if exists set_lineworks_hook(text);
-- p_url null keeps the URL (to change only the names setting); '' turns it off.
create or replace function set_lineworks_hook(p_url text, p_names boolean default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ設定できます'; end if;
  if p_url is null then
    update company_hooks set include_names = coalesce(p_names, include_names), updated_at = now() where company_id = my_company();
    return lineworks_hook();
  end if;
  p_url := nullif(trim(p_url), '');
  if p_url is not null and p_url !~ '^https://webhook\.worksmobile\.com/message/[A-Za-z0-9_-]{8,200}$' then
    raise exception 'LINE WORKSの「Incoming Webhook」で発行したURL（https://webhook.worksmobile.com/message/…）を貼り付けてください';
  end if;
  insert into company_hooks (company_id, lineworks_url, include_names) values (my_company(), p_url, coalesce(p_names, false))
  on conflict (company_id) do update set lineworks_url = excluded.lineworks_url,
    include_names = coalesce(p_names, company_hooks.include_names), updated_at = now();
  return lineworks_hook();
end $$;
revoke all on function set_lineworks_hook(text, boolean) from public, anon;
grant execute on function set_lineworks_hook(text, boolean) to authenticated;

-- Internal: one message to the company's room (title, text, a button to the dashboard).
create or replace function lineworks_send(p_company uuid, p_title text, p_text text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u text; rid bigint;
begin
  select lineworks_url into u from company_hooks where company_id = p_company;
  if u is null then return; end if;
  rid := net.http_post(
    url := u,
    body := jsonb_build_object('title', left(p_title, 100), 'body', jsonb_build_object('text', left(coalesce(p_text, ''), 1000)),
                               'button', jsonb_build_object('label', 'ダッシュボードを開く', 'url', fleet_url())),
    headers := '{"Content-Type": "application/json"}'::jsonb,
    timeout_milliseconds := 5000);
  update company_hooks set last_request = rid, last_at = now() where company_id = p_company;
end $$;
revoke all on function lineworks_send(uuid, text, text) from public, anon, authenticated;

-- 設定の「テスト送信」.
create or replace function lineworks_test() returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  if not exists (select 1 from company_hooks where company_id = my_company() and lineworks_url is not null) then
    raise exception '先にURLを保存してください';
  end if;
  perform lineworks_send(my_company(), 'Kaidō Fleet', 'テスト送信です。対応が必要なお知らせ（アルコール検知、点検の未実施、速度超過など）がこのトークルームに届きます。');
end $$;
revoke all on function lineworks_test() from public, anon;
grant execute on function lineworks_test() to authenticated;

-- Each new alert. Runs after the wording trigger. Never blocks the insert.
-- * Sample loads and bulk seeding (fleet.seeding) never post.
-- * At most 10 posts per company per 10 minutes; the rest are counted and a summary goes out when the
--   window ends (next alert, or the 10-minute pg_cron sweep below), so a burst never floods the room.
--   アルコール検知, 事故・ヒヤリハット and pin_lock are never held.
-- * Room members may not all be managers, so by default the post names only the van and what happened,
--   not the person or the reading. 設定 can turn names on.
create or replace function alerts_lineworks() returns trigger
language plpgsql security definer set search_path = public as $$
declare h company_hooks; van text; t text; b text;
begin
  if new.kind = 'due_date' or current_setting('fleet.seeding', true) = 'on' then return new; end if;
  begin
    select * into h from company_hooks where company_id = new.company_id for update;
    if h.lineworks_url is null then return new; end if;
    -- アルコール検知, 事故・ヒヤリハット and a locked PIN always go out at once and never use up the cap.
    if new.kind in ('alcohol', 'pin_lock', 'incident') then
      null;
    elsif h.window_start is null or h.window_start < now() - interval '10 minutes' then
      if h.held > 0 then
        perform lineworks_send(new.company_id, 'Kaidō Fleet', format('直前の10分間に、ほか%s件のお知らせがありました。ダッシュボードで確認してください。', h.held));
      end if;
      update company_hooks set window_start = now(), window_n = 1, held = 0 where company_id = new.company_id;
    elsif h.window_n >= 10 then
      update company_hooks set held = held + 1 where company_id = new.company_id;
      return new;
    else
      update company_hooks set window_n = window_n + 1 where company_id = new.company_id;
    end if;
    if h.include_names then
      t := new.title; b := coalesce(new.body, '');
    else
      select name into van from vehicles where id = new.vehicle_id;
      van := coalesce(nullif(van, ''), '車両');
      t := case new.kind
        when 'alcohol' then format('%sでアルコール検知。確認してください', van)
        when 'inspection' then format('%sの日常点検に要確認の項目があります', van)
        when 'speeding' then format('%sで速度超過がありました', van)
        when 'missing_check' then format('%sの点検が未実施です', van)
        when 'incident' then '事故・ヒヤリハットの報告があります'
        when 'pin_lock' then '管理者の暗証番号がロックされました'
        else '対応が必要なお知らせがあります' end;
      t := coalesce(t, '対応が必要なお知らせがあります');
      b := 'くわしくはダッシュボードで確認してください。';
    end if;
    perform lineworks_send(new.company_id, t, b);
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function alerts_lineworks() from public, anon, authenticated;
drop trigger if exists alerts_lineworks on alerts;
create trigger alerts_lineworks after insert on alerts for each row execute function alerts_lineworks();

-- Held-back alerts are announced even if no new alert comes: every 10 minutes, any company whose window
-- has ended with something held gets one summary post.
create or replace function lineworks_flush() returns int
language plpgsql security definer set search_path = public as $$
declare h record; n int := 0;
begin
  for h in select company_id, held from company_hooks
            where lineworks_url is not null and held > 0 and window_start < now() - interval '10 minutes' for update skip locked loop
    begin  -- one company's failure never stops the others
      perform lineworks_send(h.company_id, 'Kaidō Fleet', format('直前の10分間に、ほか%s件のお知らせがありました。ダッシュボードで確認してください。', h.held));
      update company_hooks set held = 0, window_start = null, window_n = 0 where company_id = h.company_id;
      n := n + 1;
    exception when others then null;
    end;
  end loop;
  return n;
end $$;
revoke all on function lineworks_flush() from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'fleet-lineworks-flush';
    perform cron.schedule('fleet-lineworks-flush', '*/10 * * * *', 'select public.lineworks_flush()');
  else
    -- Supabase: Database > Extensions > pg_cron を有効にしてから、このファイルをもう一度実行してください。
    raise warning 'pg_cron を有効にしてください（Database > Extensions）。有効にしてからこのファイルをもう一度実行すると、まとめた通知が10分ごとに送られます。';
  end if;
end $$;
