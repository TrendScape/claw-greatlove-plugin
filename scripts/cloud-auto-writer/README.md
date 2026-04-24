# greatlove-auto-writer

A tiny systemd daemon that lives on the OpenClaw host and watches Supabase for
`plugin_tokens` INSERTs. When the bound user (`GREATLOVE_USER_ID`) completes a
pairing, this writes the new `pluginToken` into `~/.openclaw/openclaw.json`
and restarts the gateway — so the user never has to touch OpenClaw.

## What it does

```
   APP user taps "绑定"
           │
           ▼
   /pair/complete (Edge Function)
           │
           ▼ (INSERT plugin_tokens row)
   Supabase Realtime broadcast
           │
           ▼ (postgres_changes event)
   ┌─────────────────────────────────────┐
   │ /opt/greatlove-auto-writer          │
   │  (systemd: greatlove-auto-writer)    │
   │                                      │
   │   1. read openclaw.json              │
   │   2. merge channels.greatlove.{      │
   │        apiUrl, pluginToken,          │
   │        enabled: true                 │
   │      }                               │
   │   3. backup + write                  │
   │   4. systemctl restart openclaw-gateway
   └─────────────────────────────────────┘
```

## Install (remote host)

From the dev machine:

```bash
export SSHPASS='<root password>'                     # optional if ssh key is set up
export PRODUCTION_SSH_HOST='root@34.214.173.16'
export SUPABASE_SERVICE_ROLE_KEY='sb_secret_...'     # host-local secret
export GREATLOVE_USER_ID='9721b610-8157-41e7-a3f7-f53c185e4809'   # the Supabase Auth user

./scripts/cloud-auto-writer/install.sh
```

The script:
- Packs this directory (excluding `install.sh`)
- `scp`s to `/tmp/`
- `ssh`'s in and installs to `/opt/greatlove-auto-writer`
- Writes `/etc/greatlove-auto-writer/env` (chmod 600)
- Installs + enables + starts the systemd service

## Files laid down on remote

```
/opt/greatlove-auto-writer/
├── auto-writer.mjs
├── package.json
├── node_modules/            ← installed by npm at install time
└── greatlove-auto-writer.service

/etc/greatlove-auto-writer/
└── env                      ← chmod 600, contains SERVICE_ROLE_KEY + USER_ID

/etc/systemd/system/
└── greatlove-auto-writer.service   ← copied from /opt/ directory
```

## Follow logs

```bash
ssh root@34.214.173.16 journalctl -u greatlove-auto-writer -f
```

## Security notes

- `service_role_key` is stored in `/etc/greatlove-auto-writer/env` with mode `600`,
  readable only by root.
- The daemon runs as root so it can write `~/openclaw/.openclaw/openclaw.json`
  (owned by `openclaw` user) and call `systemctl restart`. Writing preserves
  file ownership since Node's `writeFileSync` just truncates the existing inode.
- Trust model: this host is already the exclusive runtime for this user's AI
  sessions; adding service_role here doesn't materially expand blast radius
  versus a host-compromise scenario.
- For multi-tenant hosting (one machine serving many users), replace
  `service_role_key` with a scoped per-host credential (out of scope for v0.1).

## Uninstall

```bash
ssh root@34.214.173.16 bash -c '
  systemctl disable --now greatlove-auto-writer
  rm -rf /opt/greatlove-auto-writer /etc/greatlove-auto-writer /etc/systemd/system/greatlove-auto-writer.service
  systemctl daemon-reload
'
```
