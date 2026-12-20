#!/usr/bin/env bash
set -euo pipefail

if [[ "${CONFIRM_STAGING_BYPASS:-}" != 'ENABLE_TEMPORARILY' ]]; then
  echo 'Set CONFIRM_STAGING_BYPASS=ENABLE_TEMPORARILY to enable this emergency bypass.' >&2
  exit 2
fi
project_ref="${SUPABASE_PROJECT_REF:-}"
if [[ ! "$project_ref" =~ ^[a-z0-9]{20}$ ]]; then
  echo 'SUPABASE_PROJECT_REF must be the staging project reference.' >&2
  exit 2
fi
# This turns on signup without proof of phone ownership, and it sets
# APP_ENV=staging on the target. Production must never receive it: the
# operator restates the staging ref and names production, which must differ.
if [[ "${CONFIRM_STAGING_PROJECT_REF:-}" != "$project_ref" ]]; then
  echo 'Set CONFIRM_STAGING_PROJECT_REF to the same staging ref to confirm the target.' >&2
  exit 2
fi
if [[ -z "${PRODUCTION_PROJECT_REF:-}" || "$PRODUCTION_PROJECT_REF" == "$project_ref" ]]; then
  echo 'Set PRODUCTION_PROJECT_REF to the production project; it must differ from the target.' >&2
  exit 2
fi

supabase secrets set APP_ENV=staging ALLOW_STAGING_DIRECT_AUTH=true --project-ref "$project_ref"
supabase functions deploy staging-direct-signup --project-ref "$project_ref"
echo 'WARNING: staging-direct-signup is enabled. Run disable-direct-signup.sh when finished.'
