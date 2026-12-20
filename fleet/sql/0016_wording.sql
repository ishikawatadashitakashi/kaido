-- Round 13: alert wording, written for a Japanese manager rather than translated.
-- Every alert leads with the person, then the van: 「佐々木 恵（21号車）」.
-- One BEFORE trigger rewrites the text however the alert was raised, so older
-- functions that insert alerts need no change. Safe to run more than once.

create or replace function alerts_wording() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text; van text; ch checks; se speed_events;
begin
  select display_name into who from members where user_id = new.driver_id;
  select name into van from vehicles where id = new.vehicle_id;
  who := case when who is null then coalesce(van, '')
              when van is null then who
              else format('%s（%s）', who, van) end;

  if new.kind = 'alcohol' then
    select * into ch from checks where id = new.ref_id;
    new.title := format('%s アルコール検知 %s mg/L', who,
                        to_char(coalesce(ch.alcohol_mg_per_l, 0), 'FM0.00'));
    new.body := '安全運転管理者が確認し、指示事項を記録するまでこの車両は運転できません。';
  elsif new.kind = 'inspection' then
    new.title := format('%s 日常点検で要確認', who);
    if new.body = '体調または点検項目に問題あり' then
      new.body := '体調不良の申告、または点検項目に異常があります。';
    end if;
  elsif new.kind = 'speeding' then
    select * into se from speed_events where id = new.ref_id;
    if se.id is not null then
      new.title := format('%s 速度超過 %s km/h（制限 %s km/h）%s', who, round(se.max_speed_kmh), se.limit_kmh,
                          coalesce('・' || nullif(se.road_name, ''), ''));
      new.body := format('%s から %s 秒間', to_char(se.started_at at time zone 'Asia/Tokyo', 'HH24:MI'),
                         greatest(1, round(extract(epoch from se.ended_at - se.started_at))));
    end if;
  elsif new.kind = 'missing_check' then
    select * into ch from checks where id = new.ref_id;
    new.title := format('%s 運転後のアルコールチェック未実施', who);
    if ch.id is not null then
      new.body := to_char(ch.checked_at at time zone 'Asia/Tokyo', 'FMMM月FMDD日') || '、運転前のチェックのあとに運転後のチェックが記録されていません。';
    end if;
  elsif new.kind = 'location' then
    new.title := format('%s 位置情報がオフ', who);
  end if;
  new.title := replace(new.title, '） ', '）');
  return new;
end $$;

drop trigger if exists alerts_wording on alerts;
create trigger alerts_wording before insert or update of title, body on alerts
  for each row execute function alerts_wording();

-- Rewrite the alerts that are already there.
update alerts set title = title where kind in ('alcohol', 'inspection', 'speeding', 'missing_check', 'location');

revoke all on function alerts_wording() from public, anon, authenticated;
