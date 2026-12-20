-- Round 27b: sign-up safety. Safe to run more than once.
-- * create_company: trims, needs 1-100 characters, and never makes a second company for someone already in one.
-- * join_company: someone who made an empty company by mistake (a driver who pressed 「新しく会社を登録」)
--   can still use their invite. The empty company is removed only if they are its only member and it has
--   no vans, checks or customer sites; otherwise the old rule stands (no switching company with a code).

create or replace function create_company(company_name text, admin_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid; o uuid;
begin
  if auth.uid() is null then raise exception 'ログインしてください'; end if;
  select company_id into c from members where user_id = auth.uid();
  if c is not null then return c; end if;   -- already in a company (e.g. a second tab got there first)
  company_name := trim(coalesce(company_name, '')); admin_name := trim(coalesce(admin_name, ''));
  if length(company_name) not between 1 and 100 then raise exception '会社名を入れてください（100文字まで）'; end if;
  if length(admin_name) not between 1 and 100 then raise exception 'お名前を入れてください（100文字まで）'; end if;
  insert into companies (name) values (company_name) returning id into c;
  insert into offices (company_id, name) values (c, '本社') returning id into o;
  insert into members (user_id, company_id, office_id, role, display_name) values (auth.uid(), c, o, 'admin', admin_name);
  return c;
end $$;
revoke all on function create_company(text, text) from public, anon;
grant execute on function create_company(text, text) to authenticated;

-- One line per company removed this way (who, which company, when).
create table if not exists company_deletions (
  id bigserial primary key, user_id uuid, company_id uuid, company_name text, deleted_at timestamptz not null default now());
alter table company_deletions enable row level security;   -- no policies: kept for support only
revoke all on company_deletions from anon, authenticated;

-- True when the company holds nothing but its office and one member: no vans, checks, sites, jobs,
-- managers, detectors, invites, holidays, licences, PINs or a LINE WORKS hook. Tables from later
-- migrations are checked only if they exist.
create or replace function company_is_empty(p_company uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare t text; hit boolean;
begin
  if (select count(*) from members where company_id = p_company) <> 1 then return false; end if;
  foreach t in array array['vehicles', 'checks', 'locations', 'jobs', 'safety_managers', 'detectors', 'invites',
                           'company_holidays', 'licences', 'manager_pins', 'company_hooks', 'instructions', 'equipment'] loop
    if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = t and column_name = 'company_id') then
      execute format('select exists (select 1 from %I where company_id = $1)', t) into hit using p_company;
      if hit then return false; end if;
    end if;
  end loop;
  return true;
end $$;
revoke all on function company_is_empty(uuid) from public, anon, authenticated;

create or replace function join_company(code text, name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid; o uuid; inv invites; me members; oldname text;
begin
  select * into me from members where user_id = auth.uid();
  -- Lock the single-use code so two people can't use it at the same moment.
  select * into inv from invites i where i.code = upper(trim(join_company.code)) and i.used_at is null and i.expires_at > now() for update;
  if inv.code is not null then c := inv.company_id; o := inv.office_id;
  else
    select id into c from companies where invite_code = upper(trim(join_company.code));
    if c is null then raise exception '招待コードが正しくないか、期限が切れています'; end if;
    select id into o from offices where company_id = c order by created_at limit 1;
  end if;
  if me.user_id is not null and me.company_id <> c then
    -- Leaving is allowed only from a company this person made alone that holds nothing yet.
    select x.name into oldname from companies x where x.id = me.company_id for update;   -- nobody joins it meanwhile
    if company_is_empty(me.company_id) then
      insert into company_deletions (user_id, company_id, company_name) values (auth.uid(), me.company_id, oldname);
      delete from companies where id = me.company_id;   -- cascades to its office and this membership
      me := null;
    else
      raise exception 'すでに別の会社に参加しています';
    end if;
  end if;
  if me.user_id is not null and not me.active then raise exception 'このアカウントは無効になっています。管理者に連絡してください'; end if;
  insert into members (user_id, company_id, office_id, display_name)
  values (auth.uid(), c, o, coalesce(nullif(trim(name), ''), inv.name))
  on conflict (user_id) do update set display_name = excluded.display_name;
  if inv.code is not null then update invites set used_by = auth.uid(), used_at = now() where invites.code = inv.code; end if;
  return c;
end $$;
