-- SMART-POS 1.1.3 — Family device presence
-- ร้านเดียว / สมาชิกครอบครัวหลายบัญชี / ไม่เพิ่ม shop_id
-- ใช้ RPC เท่านั้น; ไม่เปิดสิทธิ์อ่าน/เขียนตารางโดยตรงให้ authenticated

create table if not exists public.device_sessions (
  user_id uuid not null references public.app_users(id) on delete cascade,
  device_id text not null check (length(device_id) between 8 and 80),
  device_label text not null default 'อุปกรณ์',
  app_version text,
  last_seen_at timestamptz not null default now(),
  last_refresh_at timestamptz,
  last_upload_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (user_id, device_id)
);

create index if not exists device_sessions_last_seen_idx
  on public.device_sessions (last_seen_at desc);

alter table public.device_sessions enable row level security;
revoke all on public.device_sessions from anon, authenticated;

create or replace function public.device_heartbeat(
  p_device_id text,
  p_device_label text default 'อุปกรณ์',
  p_app_version text default null,
  p_last_refresh_at timestamptz default null,
  p_last_upload_at timestamptz default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  v_seen timestamptz;
begin
  select * into u from public._me();
  if u.id is null then raise exception 'บัญชีนี้ไม่มีสิทธิ์ใช้งาน'; end if;
  if p_device_id is null or length(p_device_id) < 8 or length(p_device_id) > 80 then
    raise exception 'รหัสอุปกรณ์ไม่ถูกต้อง';
  end if;

  insert into public.device_sessions
    (user_id, device_id, device_label, app_version, last_seen_at, last_refresh_at, last_upload_at)
  values
    (u.id, p_device_id, coalesce(nullif(left(trim(p_device_label), 60), ''), 'อุปกรณ์'),
     nullif(left(trim(coalesce(p_app_version, '')), 20), ''),
     now(), p_last_refresh_at, p_last_upload_at)
  on conflict (user_id, device_id) do update set
    device_label = excluded.device_label,
    app_version = excluded.app_version,
    last_seen_at = now(),
    last_refresh_at = coalesce(excluded.last_refresh_at, device_sessions.last_refresh_at),
    last_upload_at = coalesce(excluded.last_upload_at, device_sessions.last_upload_at)
  returning last_seen_at into v_seen;

  return jsonb_build_object('ok', true, 'last_seen_at', v_seen);
end $$;

create or replace function public.family_device_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  result jsonb;
begin
  select * into u from public._me();
  if u.id is null then raise exception 'บัญชีนี้ไม่มีสิทธิ์ใช้งาน'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'device_id', left(d.device_id, 8),
    'device_label', d.device_label,
    'user_name', a.name,
    'role', a.role,
    'app_version', d.app_version,
    'last_seen_at', d.last_seen_at,
    'last_refresh_at', d.last_refresh_at,
    'last_upload_at', d.last_upload_at,
    'online', d.last_seen_at >= now() - interval '90 seconds'
  ) order by d.last_seen_at desc), '[]'::jsonb)
  into result
  from public.device_sessions d
  join public.app_users a on a.id = d.user_id and a.active
  where d.last_seen_at >= now() - interval '30 days'
    and (u.role in ('OWNER','MANAGER') or d.user_id = u.id);

  return result;
end $$;

revoke all on function public.device_heartbeat(text,text,text,timestamptz,timestamptz) from public, anon, authenticated;
revoke all on function public.family_device_status() from public, anon, authenticated;
grant execute on function public.device_heartbeat(text,text,text,timestamptz,timestamptz) to authenticated;
grant execute on function public.family_device_status() to authenticated;
