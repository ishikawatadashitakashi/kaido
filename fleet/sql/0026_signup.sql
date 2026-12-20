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

create or replace function join_company(code text, name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid; o uuid; inv invites; me members;
begin
  select * into me from members where user_id = auth.uid();
  select * into inv from invites i where i.code = upper(trim(join_company.code)) and i.used_at is null and i.expires_at > now();
  if inv.code is not null then c := inv.company_id; o := inv.office_id;
  else
    select id into c from companies where invite_code = upper(trim(join_company.code));
    if c is null then raise exception '招待コードが正しくないか、期限が切れています'; end if;
    select id into o from offices where company_id = c order by created_at limit 1;
  end if;
  if me.user_id is not null and me.company_id <> c then
    -- Leaving is allowed only from an empty company this person made alone.
    if (select count(*) from members where company_id = me.company_id) = 1
       and not exists (select 1 from vehicles where company_id = me.company_id)
       and not exists (select 1 from checks where company_id = me.company_id)
       and not exists (select 1 from locations where company_id = me.company_id) then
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
