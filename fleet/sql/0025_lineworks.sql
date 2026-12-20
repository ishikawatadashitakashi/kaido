-- Round 25: LINE WORKS に通知. Many small Japanese firms run their office on LINE WORKS, so each new
-- 対応が必要 alert can also go to one of the company's talk rooms, through LINE WORKS' free
-- 「Incoming Webhook」 app (admin adds the app, invites its bot to the room, issues a URL). No account
-- on our side and no cost. The URL works like a password, so only its last 4 characters are ever shown.
-- Needs pg_net (already on for push). Safe to run more than once.

create table if not exists company_hooks (
  company_id uuid primary key references companies on delete cascade,
  lineworks_url text,
  updated_at timestamptz not null default now(),
  last_status int, last_at timestamptz
);
alter table company_hooks enable row level security;   -- no policies: only the functions below touch it
revoke all on company_hooks from anon, authenticated;

-- Shown in 設定: whether it is on, and the URL's last 4 characters.
create or replace function lineworks_hook() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when not is_manager() then null else coalesce(
    (select jsonb_build_object('on', lineworks_url is not null, 'tail', right(lineworks_url, 4)) from company_hooks where company_id = my_company()),
    '{"on": false}') end;
$$;
revoke all on function lineworks_hook() from public, anon;
grant execute on function lineworks_hook() to authenticated;

-- Empty or null turns it off.
create or replace function set_lineworks_hook(p_url text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not is_manager() then raise exception '管理者のみ設定できます'; end if;
  p_url := nullif(trim(p_url), '');
  if p_url is not null and p_url !~ '^https://webhook\.worksmobile\.com/message/[A-Za-z0-9_-]{8,200}$' then
    raise exception 'LINE WORKSの「Incoming Webhook」で発行したURL（https://webhook.worksmobile.com/message/…）を貼り付けてください';
  end if;
  insert into company_hooks (company_id, lineworks_url) values (my_company(), p_url)
  on conflict (company_id) do update set lineworks_url = excluded.lineworks_url, updated_at = now();
  return lineworks_hook();
end $$;
revoke all on function set_lineworks_hook(text) from public, anon;
grant execute on function set_lineworks_hook(text) to authenticated;

-- Internal: one message to the company's room (title, text, a button to the dashboard).
create or replace function lineworks_send(p_company uuid, p_title text, p_text text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u text;
begin
  select lineworks_url into u from company_hooks where company_id = p_company;
  if u is null then return; end if;
  perform net.http_post(
    url := u,
    body := jsonb_build_object('title', left(p_title, 100), 'body', jsonb_build_object('text', left(coalesce(p_text, ''), 1000)),
                               'button', jsonb_build_object('label', 'ダッシュボードを開く', 'url', 'https://ishikawatadashitakashi.github.io/kaido/fleet/')),
    headers := '{"Content-Type": "application/json"}'::jsonb,
    timeout_milliseconds := 5000);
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

-- Each new alert. Runs after the wording trigger, so the title is the one managers see. Never blocks the insert.
create or replace function alerts_lineworks() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'due_date' then return new; end if;   -- 期限 reminders stay on the dashboard; the room is for things to act on now
  begin
    perform lineworks_send(new.company_id, new.title, coalesce(new.body, ''));
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function alerts_lineworks() from public, anon, authenticated;
drop trigger if exists alerts_lineworks on alerts;
create trigger alerts_lineworks after insert on alerts for each row execute function alerts_lineworks();
