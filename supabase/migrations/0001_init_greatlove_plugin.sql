-- GreatLove Plugin - Supabase 建表 SQL
-- 幂等：重跑不会破坏现有数据。
-- user_id 用 text 类型以兼容现有 schema（有些项目用 auth.uid() 的 text 形式）

-- ============================================================
-- 1. messages 表（APP 用户发来的消息）
-- ============================================================
create table if not exists public.messages (
  id              uuid primary key default gen_random_uuid(),
  created_at      timestamptz not null default now(),
  sender_id       text not null,
  sender_name     text,
  conversation_id text not null,
  content         text not null default '',
  type            text not null default 'text',
  media_url       text,
  processed       boolean default false
);
alter table public.messages add column if not exists is_group     boolean not null default false;
alter table public.messages add column if not exists is_mentioned boolean default false;
alter table public.messages add column if not exists app_id       text;
alter table public.messages add column if not exists metadata     jsonb default '{}'::jsonb;

-- ============================================================
-- 2. replies 表（bot 回复给用户）
-- ============================================================
create table if not exists public.replies (
  id                   uuid primary key default gen_random_uuid(),
  created_at           timestamptz not null default now(),
  reply_to_message_id  uuid references public.messages(id),
  conversation_id      text not null,
  sender_id            text not null default 'bot',
  content              text not null default '',
  type                 text not null default 'text',
  media_url            text
);
alter table public.replies add column if not exists app_id text;

-- ============================================================
-- 3. plugin_tokens 表（颁发给插件用户的凭据，可随时吊销）
-- user_id 用 text 兼容现有 schema
-- ============================================================
create table if not exists public.plugin_tokens (
  id         uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  user_id    text not null,
  token      text not null unique default encode(gen_random_bytes(32), 'hex'),
  name       text,           -- token 备注，如 "我的电脑"
  enabled    boolean not null default true,
  last_used  timestamptz
);

-- ============================================================
-- 4. 开启 Realtime
-- ============================================================
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table public.messages;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'replies'
  ) then
    alter publication supabase_realtime add table public.replies;
  end if;
  -- Needed for auto-writer: pick up new plugin_token INSERTs and apply to config
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'plugin_tokens'
  ) then
    alter publication supabase_realtime add table public.plugin_tokens;
  end if;
end $$;

-- ============================================================
-- 5. RLS 策略
-- ============================================================
alter table public.messages enable row level security;
alter table public.replies enable row level security;
alter table public.plugin_tokens enable row level security;

-- APP 用户只能插入自己的消息
drop policy if exists "users insert own messages" on public.messages;
create policy "users insert own messages"
  on public.messages for insert to authenticated
  with check (sender_id = auth.uid()::text);

-- APP 用户只能读自己的消息
drop policy if exists "users read own messages" on public.messages;
create policy "users read own messages"
  on public.messages for select to authenticated
  using (conversation_id = auth.uid()::text or sender_id = auth.uid()::text);

-- APP 用户读自己的 bot 回复
drop policy if exists "users read own replies" on public.replies;
create policy "users read own replies"
  on public.replies for select to authenticated
  using (conversation_id = auth.uid()::text);

-- APP 用户管理自己的 plugin_tokens
-- 兼容 user_id 为 text 或 uuid 两种 schema
drop policy if exists "users manage own tokens" on public.plugin_tokens;
create policy "users manage own tokens"
  on public.plugin_tokens for all to authenticated
  using (user_id::text = auth.uid()::text)
  with check (user_id::text = auth.uid()::text);

-- Edge Function 用 service_role，跳过 RLS，不需要额外策略

-- ============================================================
-- 6. Storage Bucket（媒体文件）
-- ============================================================
insert into storage.buckets (id, name, public)
values ('greatlove-media', 'greatlove-media', true)
on conflict do nothing;

-- public bucket：允许任何人读（生成的 publicUrl 就能直接用）
drop policy if exists "greatlove-media public read" on storage.objects;
create policy "greatlove-media public read"
  on storage.objects for select
  using (bucket_id = 'greatlove-media');

-- 写入只给 service_role（Edge Function），前端不能直接上传
-- 故不开任何 insert/update/delete policy，authenticated 用户默认被 RLS 拒绝

-- ============================================================
-- 7. 辅助：发消息给 bot 的快捷函数（可选）
-- APP 可以直接 insert into messages，也可以调这个函数
-- ============================================================
create or replace function public.send_to_bot(
  p_content text,
  p_type text default 'text',
  p_media_url text default null
) returns uuid
language plpgsql
security invoker
as $$
declare
  v_id uuid;
begin
  insert into public.messages (sender_id, conversation_id, content, type, media_url)
  values (auth.uid()::text, auth.uid()::text, p_content, p_type, p_media_url)
  returning id into v_id;
  return v_id;
end;
$$;
