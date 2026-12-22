-- Round 33b: 「指導した」 writes one record per alert, however often it is pressed.
-- The alert row is locked, an existing record is returned instead of a second one, and the note goes to the
-- speeding event in the same call, so the dashboard needs no second call. Grants carry over from 0019.
-- Safe to run more than once.

create or replace function coach_alert(p_alert uuid, p_note text default null, p_training uuid default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare a alerts; tid uuid := p_training;
begin
  if not is_manager() then raise exception '管理者のみ操作できます'; end if;
  select * into a from alerts where id = p_alert and company_id = my_company() for update;
  if a.id is null then raise exception '見つかりません'; end if;
  -- Already coached: a retry after a lost reply, or a second manager, gets the same record back.
  if a.training_id is not null then return a.training_id; end if;
  if tid is null then
    insert into trainings (company_id, held_on, topic, note, attendees, created_by, created_name)
    values (a.company_id, (now() at time zone 'Asia/Tokyo')::date, '個別指導：' || a.title, nullif(btrim(p_note), ''),
            case when a.driver_id is null then '{}' else array[a.driver_id] end,
            auth.uid(), (select display_name from members where user_id = auth.uid()))
    returning id into tid;
  elsif not exists (select 1 from trainings where id = tid and company_id = my_company()) then raise exception '見つかりません';
  end if;
  update alerts set training_id = tid, resolved_at = coalesce(resolved_at, now()), resolved_by = coalesce(resolved_by, auth.uid())
  where id = p_alert;
  if a.kind = 'speeding' then update speed_events set coaching_note = nullif(btrim(p_note), '') where id = a.ref_id and company_id = a.company_id; end if;
  return tid;
end $$;
