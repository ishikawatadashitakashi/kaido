-- Kaidō Fleet 0010: driver consent to location recording (APPI purpose notice).
-- A driver reads 位置情報の取り扱い in the app when they join and taps 同意する. The time and the notice version are kept,
-- with a history row each time (a new version of the notice asks again). Managers see who has agreed in メンバー.

alter table members add column if not exists location_consent_at timestamptz;
alter table members add column if not exists location_consent_version text;

create table if not exists location_consents (
  id bigint generated always as identity primary key,
  company_id uuid not null references companies(id) on delete cascade,
  user_id uuid not null references members(user_id) on delete cascade,
  version text not null,
  accepted_at timestamptz not null default now()
);
create index if not exists location_consents_user_idx on location_consents (user_id, accepted_at desc);
alter table location_consents enable row level security;
drop policy if exists "own_or_manager_read" on location_consents;
create policy "own_or_manager_read" on location_consents for select
  using (company_id = my_company() and (user_id = auth.uid() or is_manager()));
-- No insert/update/delete policies: rows are only written by accept_location_policy below.

create or replace function accept_location_policy(p_version text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare c uuid := my_company(); t timestamptz := now();
begin
  if c is null then raise exception '会社に参加していません'; end if;
  if coalesce(trim(p_version), '') = '' then raise exception 'バージョンがありません'; end if;
  insert into location_consents (company_id, user_id, version, accepted_at) values (c, auth.uid(), p_version, t);
  update members set location_consent_at = t, location_consent_version = p_version where user_id = auth.uid();
  return t;
end $$;

revoke all on function accept_location_policy(text) from public, anon;
grant execute on function accept_location_policy(text) to authenticated;
grant select on location_consents to authenticated;
