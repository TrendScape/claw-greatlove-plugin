#!/usr/bin/env bash
# Deploy the GreatLove OpenClaw plugin backend to Supabase.
#
# Requires:
#   - supabase CLI installed and logged in (`supabase login`)
#   - Access token with this project linked (see README)
#
# Usage:
#   ./scripts/deploy.sh             # deploys both migrations and function
#   ./scripts/deploy.sh migrations  # only run SQL migrations
#   ./scripts/deploy.sh functions   # only deploy edge function
set -euo pipefail

PROJECT_REF="${SUPABASE_PROJECT_REF:-edaygteqqoqezshlxmmx}"
MODE="${1:-all}"

cd "$(dirname "$0")/.."

check_cli() {
  if ! command -v supabase >/dev/null 2>&1; then
    echo "ERROR: supabase CLI not found. Install: https://supabase.com/docs/guides/cli" >&2
    exit 1
  fi
}

link_project() {
  if [[ ! -f supabase/.temp/project-ref ]] || [[ "$(cat supabase/.temp/project-ref 2>/dev/null)" != "$PROJECT_REF" ]]; then
    echo ">>> Linking Supabase project $PROJECT_REF..."
    supabase link --project-ref "$PROJECT_REF"
  fi
}

deploy_migrations() {
  echo ">>> Running migrations on $PROJECT_REF..."
  supabase db push
}

deploy_functions() {
  echo ">>> Deploying Edge Function: greatlove-plugin..."
  supabase functions deploy greatlove-plugin --project-ref "$PROJECT_REF" --no-verify-jwt
  echo
  echo "Function URL: https://$PROJECT_REF.supabase.co/functions/v1/greatlove-plugin"
  echo "Plugin apiUrl config: https://$PROJECT_REF.supabase.co/functions/v1/greatlove-plugin"
}

check_cli
link_project

case "$MODE" in
  all)
    deploy_migrations
    deploy_functions
    ;;
  migrations|db)
    deploy_migrations
    ;;
  functions|fn)
    deploy_functions
    ;;
  *)
    echo "Usage: $0 [all|migrations|functions]" >&2
    exit 1
    ;;
esac

echo
echo "Done. Next: run scripts/smoke-test.sh to verify."
