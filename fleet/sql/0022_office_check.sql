-- Round 20: 事務所の端末 (office tablet). Drivers check at the office's fixed detector on one shared
-- tablet signed in as a manager. The manager is there in person, so a clean check is confirmed (対面)
-- at the same time. Safe to run more than once. Needs 0019 (confirm_checks with the company window).

create or replace function office_check(p_driver uuid, p_vehicle uuid, p_kind check_kind, p_mg numeric,
  p_detector uuid, p_photo_path text, p_feeling_ok boolean default true, p_inspection jsonb default '{}',
  p_checked_at timestamptz default now()) returns jsonb
language plpgsql security definer set search_path = public as $$
declare co uuid := my_company(); id uuid; ok boolean; n int := 0; insp_ok boolean;
begin
  if not is_manager() then raise exception '管理者のアカウントでログインした端末でのみ使えます'; end if;
  if not exists (select 1 from members where user_id = p_driver and company_id = co and coalesce(active, true)) then raise exception 'ドライバーが見つかりません'; end if;
  if not exists (select 1 from vehicles where vehicles.id = p_vehicle and company_id = co) then raise exception '車両が見つかりません'; end if;
  if not exists (select 1 from detectors where detectors.id = p_detector and company_id = co and retired_on is null) then raise exception '検知器を選んでください'; end if;
  if p_photo_path is null or left(p_photo_path, length(co::text) + 8) <> co::text || '/checks/' then raise exception '写真を撮影してください'; end if;
  if p_mg is null or p_mg < 0 or p_mg > 2 then raise exception '検知器の数値を確認してください'; end if;
  insp_ok := p_kind = 'post' or not exists (select 1 from jsonb_each_text(coalesce(p_inspection, '{}')) e where e.key <> 'note' and e.value = 'ng');
  insert into checks (company_id, vehicle_id, driver_id, kind, checked_at, method, alcohol_mg_per_l, face_photo_path,
                      feeling_ok, inspection, inspection_ok, detector_id)
  values (co, p_vehicle, p_driver, p_kind, coalesce(p_checked_at, now()), 'in_person', round(p_mg, 2), p_photo_path,
          coalesce(p_feeling_ok, true), case when p_kind = 'pre' then coalesce(p_inspection, '{}') else '{}' end, insp_ok, p_detector)
  returning checks.id into id;
  ok := p_mg = 0 and coalesce(p_feeling_ok, true) and insp_ok;
  -- Face to face with the manager who holds the tablet: confirm now (same rules and record book fields as 点呼).
  if ok and p_driver <> auth.uid() then n := confirm_checks(array[id], 'in_person'); end if;
  return jsonb_build_object('id', id, 'confirmed', n > 0, 'ok', ok);
end $$;
revoke all on function office_check(uuid, uuid, check_kind, numeric, uuid, text, boolean, jsonb, timestamptz) from public, anon;
grant execute on function office_check(uuid, uuid, check_kind, numeric, uuid, text, boolean, jsonb, timestamptz) to authenticated;
