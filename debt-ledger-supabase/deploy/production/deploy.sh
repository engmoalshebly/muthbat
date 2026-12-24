#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
backend_dir="$(cd "$script_dir/../.." && pwd)"
env_file="${PRODUCTION_ENV_FILE:-$script_dir/.env}"
project_ref="${SUPABASE_PROJECT_REF:-}"

if [[ ! "$project_ref" =~ ^[a-z0-9]{20}$ ]]; then
  echo 'SUPABASE_PROJECT_REF must be the 20-character production project reference.' >&2
  exit 2
fi
# Production must be its own project. The operator restates the ref they intend
# to change, and it may never equal the staging project.
if [[ "${CONFIRM_PRODUCTION_PROJECT_REF:-}" != "$project_ref" ]]; then
  echo 'Set CONFIRM_PRODUCTION_PROJECT_REF to the same production ref to confirm the target.' >&2
  exit 2
fi
if [[ -z "${STAGING_PROJECT_REF:-}" || "$STAGING_PROJECT_REF" == "$project_ref" ]]; then
  echo 'Set STAGING_PROJECT_REF to the staging project; it must differ from production.' >&2
  exit 2
fi
if [[ ! -f "$env_file" ]]; then
  echo "Missing production secrets file: $env_file" >&2
  exit 2
fi

required=(APP_ENV ALLOW_STAGING_DIRECT_AUTH WHATSAPP_OTP_ENABLED PHONE_HMAC_KEY PHONE_ENCRYPTION_KEY PHONE_KEY_VERSION WORKER_SECRET NOTIFICATION_WORKER_SECRET ALLOWED_ORIGIN)
for key in "${required[@]}"; do
  value="$(sed -n "s/^${key}=//p" "$env_file" | tail -n 1)"
  if [[ -z "$value" || "$value" == replace-* ]]; then
    echo "Missing or placeholder value for $key" >&2
    exit 2
  fi
done
otp_provider="$(sed -n 's/^OTP_PROVIDER=//p' "$env_file" | tail -n 1)"
otp_provider="${otp_provider:-auto}"
has_meta=true
for key in META_WA_PHONE_NUMBER_ID META_WA_ACCESS_TOKEN META_WA_OTP_TEMPLATE_NAME; do
  value="$(sed -n "s/^${key}=//p" "$env_file" | tail -n 1)"
  if [[ -z "$value" || "$value" == replace-* ]]; then has_meta=false; fi
done
has_openwa=true
for key in OPENWA_BASE_URL OPENWA_SESSION_ID OPENWA_API_KEY; do
  value="$(sed -n "s/^${key}=//p" "$env_file" | tail -n 1)"
  if [[ -z "$value" || "$value" == replace-* ]]; then has_openwa=false; fi
done
if [[ "$otp_provider" == "meta" && "$has_meta" != "true" ]]; then
  echo 'OTP_PROVIDER=meta requires META_WA_PHONE_NUMBER_ID, META_WA_ACCESS_TOKEN, and META_WA_OTP_TEMPLATE_NAME.' >&2
  exit 2
elif [[ "$otp_provider" == "openwa" && "$has_openwa" != "true" ]]; then
  echo 'OTP_PROVIDER=openwa requires OPENWA_BASE_URL, OPENWA_SESSION_ID, and OPENWA_API_KEY.' >&2
  exit 2
elif [[ "$has_meta" != "true" && "$has_openwa" != "true" ]]; then
  echo 'Configure Meta WhatsApp Cloud API (META_WA_*) or OpenWA (OPENWA_*) secrets before deploying.' >&2
  exit 2
fi
if ! grep -qx 'APP_ENV=prod' "$env_file" || ! grep -qx 'ALLOW_STAGING_DIRECT_AUTH=false' "$env_file"; then
  echo 'Production deploy requires APP_ENV=prod and ALLOW_STAGING_DIRECT_AUTH=false.' >&2
  exit 2
fi
if ! grep -qx 'WHATSAPP_OTP_ENABLED=true' "$env_file" || ! grep -qx 'ALLOW_PHONE_PASSWORD_SIGNUP=false' "$env_file" || ! grep -qx 'ALLOW_STAGING_UNVERIFIED_PHONE_LINKS=false' "$env_file"; then
  echo 'Production requires WhatsApp OTP and disables unverified signup and phone linking.' >&2
  exit 2
fi
if [[ "$has_openwa" == "true" ]]; then
  openwa_url="$(sed -n 's/^OPENWA_BASE_URL=//p' "$env_file" | tail -n 1)"
  if [[ ! "$openwa_url" =~ ^https:// ]]; then
    echo 'OPENWA_BASE_URL must use HTTPS for production.' >&2
    exit 2
  fi
fi

cd "$backend_dir"
supabase link --project-ref "$project_ref"
# Preserve the existing hosted phone/password provider. Pushing a configuration
# with every native SMS provider disabled can turn phone sign-in off, even
# though WhatsApp verification is handled by our Edge Functions.
# Configure and verify hosted Auth separately before the production cutover.
supabase db push --include-all
supabase secrets set --env-file "$env_file"

# Signup without proof of phone ownership is never part of production. Remove
# any copy left by an earlier deploy; the function also refuses APP_ENV=prod.
for unverified_signup in phone-password-signup staging-direct-signup; do
  supabase functions delete "$unverified_signup" --project-ref "$project_ref" --yes 2>/dev/null || true
done

functions=(
  delete-account change-password bootstrap-user-contact combine-statements customer-directory customer-contacts local-notebook-import notebook-backup
  finalize-document-upload generate-statement member-invite
  process-automation-rules process-notification-outbox send-whatsapp-otp
  signed-document-upload verify-statement verify-whatsapp-otp
)
for function_name in "${functions[@]}"; do
  supabase functions deploy "$function_name" --project-ref "$project_ref"
done

echo 'Production Supabase database, secrets, and Edge Functions deployed.'
echo 'Next: run deploy/production/verify-access.sh before any release build points at this project.'
