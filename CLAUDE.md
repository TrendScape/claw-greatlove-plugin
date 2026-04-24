# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

Package manager is **pnpm 10.33.0** (pinned via `packageManager` in package.json).

```bash
pnpm type-check        # tsc --noEmit against index.ts + src/
pnpm lint              # eslint index.ts src
pnpm lint:fix          # eslint --fix + prettier
pnpm format            # prettier --write .
pnpm test              # vitest run (no test files exist yet)
pnpm test -- <pattern> # run a single test file / name pattern
pnpm test:coverage     # vitest with v8 coverage

./scripts/dev-up.sh                  # serve web clients + tail gateway logs
./scripts/dev-install.sh             # type-check + pack + install --force + restart gateway
./scripts/deploy.sh [all|migrations|functions]   # push SQL / deploy Edge Function
./scripts/smoke-test.sh              # curl-test the deployed Edge Function
./scripts/pair.sh [--write-config]   # device-flow pairing helper (6-digit code)
./scripts/test-pair-e2e.sh           # full automated pair + auth + send test
./scripts/deploy-to-production.sh    # pack + scp + remote install on myclaw host
```

There is **no build step** — `tsconfig.json` has `noEmit: true`. The plugin is published/consumed as source (`files` in package.json lists `index.ts`, `src/**/*.ts`, `openclaw.plugin.json`). OpenClaw loads `.ts` directly.

## Architecture

Two deployable components + two optional example web clients:

1. **Plugin** (Node/TS, runs inside OpenClaw) — `index.ts` + `src/`
2. **Supabase backend** (Deno Edge Functions + Postgres + Realtime) — `supabase/`
3. **`examples/my-chat/`** — standalone web chat client, same Supabase backend as the real APP (dev/test harness)
4. **`examples/app-token-manager/`** — reference UI for generating/revoking `plugin_tokens`

Security invariant: the plugin user only ever holds a `pluginToken`. Supabase `service_role_key` never leaves the Edge Function. The plugin **does** use `@supabase/supabase-js` directly — but only to open a Realtime WebSocket with a short-lived JWT minted by `/auth`. It never touches the Postgres REST API directly.

### Message flow

**Inbound (APP → bot):**
1. APP/my-chat writes a row into `public.messages` (RLS: `sender_id = auth.uid()`).
2. Plugin is subscribed to Supabase Realtime WebSocket with a JWT whose `sub = user_id`, filter `conversation_id=eq.<userId>`. Realtime's own RLS check lets the INSERT through.
3. `src/connection-manager.ts` receives it, calls `inbound-handler.ts` which pushes a `GatewayMessageEvent` into OpenClaw.

**Outbound (bot → APP):**
OpenClaw calls `greatlovePlugin.outbound.sendText/sendMedia` (or the `send` action) → `src/send-service.ts` POSTs to `<apiUrl>/send` → Edge Function writes `public.replies` (media: base64 → `greatlove-media` Storage bucket → `media_url`).

**Ack:** `inbound-handler.ts` calls `markMessageProcessed` → `<apiUrl>/ack` → sets `messages.processed=true` (dedup across multiple plugin instances).

**JWT lifecycle (admin magiclink flow, no custom JWT signing):**
1. On `gateway.start`, `connection-manager.ts` POSTs `pluginToken` to `<apiUrl>/auth`.
2. Edge Function's `mint-jwt.ts` (despite its name, it no longer signs JWTs itself):
   - verifies pluginToken row in `plugin_tokens`, `enabled=true` → resolves `user_id`
   - `admin.getUserById(user_id)` → `email`
   - `admin.generateLink({type:'magiclink', email})` → `hashed_token` (does NOT send email — admin API is for server-side link generation)
   - `auth.verifyOtp({token_hash, type:'magiclink'})` → **real Supabase session** (access_token + refresh_token signed by Supabase's own JWT secret)
   - returns `{accessToken, refreshToken, expiresAt, userId, email, supabaseUrl, supabaseAnonKey}`
3. Plugin calls `supabase.realtime.setAuth(accessToken)` and subscribes. 5 min before expiry, a timer fetches a fresh session via `/auth` and calls `setAuth` again — no reconnect needed.
4. WS drops / errors → reconnect loop with exponential backoff (max 10 attempts, cap 30s).

Why this design: we use ONLY the service_role key (auto-injected). The plugin never handles the project's JWT signing secret, and we rely on Supabase's own auth system for session issuance — so JWTs are signed/rotated by Supabase, not by us.

The old `/stream` SSE endpoint was removed because Supabase Edge Functions have a ~150–400s wall-clock limit, which broke long-lived SSE. Realtime WebSockets don't have that limit.

### The plugin contract (`src/channel.ts`)

`greatlovePlugin` is a `ChannelPlugin` that OpenClaw drives through several sub-objects. When editing, keep them coherent:

- `gateway.start/stop/getStatus` — lifecycle. `start` constructs a `ConnectionManager` per `accountId` and stores it in the module-level `connectionManagers` Map. `stop` must remove from that Map and close the Realtime connection.
- `outbound.sendText/sendMedia` — direct send path, wraps `send-service`.
- `actions` (`greatloveMessageActions`) — tool-call path used when the LLM emits a `sendMessage` tool. Goes through the **same** `send-service` functions as `outbound`.
- `config.resolveAccount` / `listAccountIds` / `isConfigured` — multi-account support. A config is "configured" iff it has `apiUrl && pluginToken`. This check appears in multiple places (channel.ts:50–51, 191, 211, 221) — keep them in sync.
- `security.resolveDmPolicy` / `groups.resolveRequireMention` — access control read from user config.

Config lives under `channels.greatlove` in `OpenClawConfig`. `src/config.ts::getConfig` extracts it; `mergeAccountWithDefaults` overlays per-account overrides. Account IDs default to `"default"`.

### Runtime injection pattern

`src/runtime.ts` holds a module-level `_runtime` set by `setGreatLoveRuntime` (exported from `index.ts`). OpenClaw calls this at plugin load. Use `getLogger()` instead of `console` so logs flow to the host. Never call `getGreatLoveRuntime()` at module import time — it throws if not yet initialized.

### Config schema dual-declaration

Zod schema in `src/config-schema.ts` and TypeScript interface in `src/types.ts` both describe `GreatLoveConfig`. The Zod version feeds `configSchema` in `channel.ts` (used by the OpenClaw UI for validation); the TS interface is for internal typing. When adding a field, update both.

### Target normalization

`normalizeTarget` / `stripTargetPrefix` in `src/config.ts` strip `greatlove:` / `gl:` / `love:` prefixes from user-supplied target IDs. `messaging.targetResolver.looksLikeId` uses `/^[a-zA-Z0-9_-]+$/` as the ID pattern — any change to accepted ID format needs to update both.

## Supabase deployment

Everything under `supabase/` is a standard Supabase CLI project. One Edge Function (`greatlove-plugin`) with internal path routing; one migration file bootstraps tables + RLS + Storage bucket.

```bash
# First time:
supabase login   # OR export SUPABASE_ACCESS_TOKEN=sbp_...
supabase link --project-ref edaygteqqoqezshlxmmx

# No secrets need to be set — all auto-injected by Supabase runtime:
#   SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY
```

`scripts/deploy.sh` handles link + db push + function deploy. The `greatlove-plugin` function handles these subpaths via `index.ts` router (two-segment aware) — the plugin's `apiUrl` config is the **base** URL and subpaths are appended client-side:

- `/health` — liveness
- `/auth` — pluginToken → Supabase session (admin.generateLink + verifyOtp)
- `/send` — bot reply → INSERT public.replies
- `/ack` — mark message processed
- `/pair/start` — device-flow initiation (anonymous, IP rate-limited)
- `/pair/complete` — APP user confirms with 6-digit code (user JWT required)
- `/pair/status` — plugin polls with watcherToken (single-read, invalidates on success)

Device flow rationale: RFC 8628 equivalent. pluginToken can still be minted manually by inserting into `plugin_tokens`, but the pairing flow is the ergonomic path.

## OpenClaw peer dependency

`peerDependencies.openclaw: ">=2026.3.24"` — the plugin imports from `openclaw/plugin-sdk/core`, `openclaw/plugin-sdk/channel-contract`, `openclaw/plugin-sdk/param-readers`, `openclaw/plugin-sdk/tool-send`. These are resolved by the host, not installed locally. Don't add `openclaw` to `dependencies`. (`@supabase/supabase-js` IS a real runtime dep now, because the plugin uses it to subscribe Realtime.)

The `openclaw` block in `package.json` drives plugin registration (channel metadata, install spec, host version requirements). `openclaw.plugin.json` is the minimal manifest the host reads at plugin-discovery time.

## Dev workflow

Three environments: local dev machine, Supabase (single project, shared with prod), myclaw.one OpenClaw host.

- **Tight loop**: `./scripts/dev-up.sh` runs `openclaw --dev` with isolated state (`~/.openclaw-dev/`) and serves both web clients. Edit TS → `pnpm type-check` → `openclaw --dev channels login greatlove` to reconnect with new code.
- **Supabase**: dev and prod both hit the same project. Use two different `plugin_tokens` rows (`name="dev"` vs `"prod"`) and two different Auth accounts to isolate conversations.
- **Production deploy**: `./scripts/deploy-to-production.sh` — confirms, packs, scp's to `root@34.214.173.16`, runs `openclaw plugins install` + `gateway restart`.

See README.md for step-by-step.
