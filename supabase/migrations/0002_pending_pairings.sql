-- Device-flow pairing: OpenClaw plugin shows a 6-digit code, APP user types it in.
-- Uses two independent secrets:
--   code          6-digit numeric, shown to user (short = typeable)
--   watcher_token 32-char hex, plugin-only (long = unguessable)
-- Splitting them means someone who sees the code can't steal the resulting pluginToken.

create table if not exists public.pending_pairings (
  id                 uuid primary key default gen_random_uuid(),
  code               text not null,                                    -- 6 digits, regenerated if collides
  watcher_token      text not null unique,                             -- plugin-only polling credential
  created_at         timestamptz not null default now(),
  expires_at         timestamptz not null default now() + interval '5 minutes',
  status             text not null default 'pending',                  -- pending | claimed | expired
  claimed_by_user_id text,
  plugin_token_id    uuid references public.plugin_tokens(id),
  attempts           integer not null default 0,                       -- wrong-code attempts by APP
  client_ip          text                                              -- for /pair/start rate limiting
);

-- Fast lookup for /pair/complete (find a pending code)
create index if not exists pending_pairings_code_pending_idx
  on public.pending_pairings (code)
  where status = 'pending';

-- Fast cleanup of expired rows
create index if not exists pending_pairings_expires_idx
  on public.pending_pairings (expires_at);

-- RLS on — but no policies. All access goes through Edge Function as service_role.
alter table public.pending_pairings enable row level security;

-- Helpful cleanup function (call from pg_cron or the Edge Function)
create or replace function public.expire_pending_pairings() returns void
language sql
as $$
  update public.pending_pairings
     set status = 'expired'
   where status = 'pending'
     and expires_at < now();

  delete from public.pending_pairings
   where expires_at < now() - interval '1 day';
$$;
