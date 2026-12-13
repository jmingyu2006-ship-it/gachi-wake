-- dayset v0.14 — 아침 알림 '한 번 더': 목표 시각 알림을 보냈는데 10분이 지나도 창문이 꺼져 있으면 한 번 더 (supabase-pulse.sql 다음, 여러 번 실행해도 안전)
alter table private.push_subs add column if not exists last_nudge date;

create or replace function public.push_claim_due(p_now timestamp with time zone default now())
returns json
language plpgsql
security definer
set search_path to 'public', 'private'
as $function$
declare ts timestamp := p_now at time zone 'Asia/Seoul'; d date := ts::date; m int := extract(hour from ts)::int * 60 + extract(minute from ts)::int;
        a json; b json; c2 json;
begin
  with upd as (
    update private.push_subs s set last_morning = d
     where s.morning
       and (not s.weekdays_only or extract(isodow from d) <= 5)
       and (s.days_mask >> (extract(dow from d)::int)) & 1 = 1
       and s.last_morning is distinct from d
       and private.plan_target(s.baseline_min, s.target_min, s.plan_start, d) between m - 9 and m
       and not exists (select 1 from public.wake_events w where w.anon_id = s.anon_id and w.day = d)
    returning s.id, s.endpoint, s.p256dh, s.auth, private.plan_target(s.baseline_min, s.target_min, s.plan_start, d) as tmin
  ) select coalesce(json_agg(json_build_object('kind', 'morning', 'endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'target', tmin)), '[]') into a from upd;
  -- 한 번 더: 오늘 아침 알림을 이미 보냈고(last_morning = 오늘), 목표 +10분이 지났는데 아직 기록이 없으면 하루 한 번
  with upd3 as (
    update private.push_subs s set last_nudge = d
     where s.morning
       and s.last_morning = d
       and s.last_nudge is distinct from d
       and private.plan_target(s.baseline_min, s.target_min, s.plan_start, d) + 10 between m - 9 and m
       and not exists (select 1 from public.wake_events w where w.anon_id = s.anon_id and w.day = d)
    returning s.endpoint, s.p256dh, s.auth, private.plan_target(s.baseline_min, s.target_min, s.plan_start, d) as tmin
  ) select coalesce(json_agg(json_build_object('kind', 'nudge', 'endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'target', tmin)), '[]') into c2 from upd3;
  with c as (
    select s.id, x.mday, x.bt, private.plan_target(s.baseline_min, s.target_min, s.plan_start, x.mday) as tmin
      from private.push_subs s,
      lateral (values (d + 1, private.plan_target(s.baseline_min, s.target_min, s.plan_start, d + 1) - s.sleep_h * 60 - 30 + 1440),
                      (d,     private.plan_target(s.baseline_min, s.target_min, s.plan_start, d) - s.sleep_h * 60 - 30)) x(mday, bt)
     where s.bedtime and ((x.mday = d + 1 and x.bt between 720 and 1439) or (x.mday = d and x.bt between 0 and 719))
       and x.bt between m - 9 and m
       and (not s.weekdays_only or extract(isodow from x.mday) <= 5)
       and (s.days_mask >> (extract(dow from x.mday)::int)) & 1 = 1
       and s.last_bedtime is distinct from x.mday
  ), upd2 as (
    update private.push_subs s set last_bedtime = c.mday from c where s.id = c.id
    returning s.endpoint, s.p256dh, s.auth, c.tmin, s.sleep_h
  ) select coalesce(json_agg(json_build_object('kind', 'bedtime', 'endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'target', tmin, 'sleep', sleep_h)), '[]') into b from upd2;
  return (select coalesce(json_agg(e), '[]') from (select json_array_elements(a) e union all select json_array_elements(c2) union all select json_array_elements(b)) z);
end; $function$;
revoke all on function public.push_claim_due(timestamp with time zone) from public, anon, authenticated;
grant execute on function public.push_claim_due(timestamp with time zone) to service_role;
