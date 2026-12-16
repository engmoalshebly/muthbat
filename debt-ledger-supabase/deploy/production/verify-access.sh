#!/usr/bin/env bash
# Read-only checks to run after every production deploy and before a release
# build points at the project. Nothing here creates users or changes data.
set -euo pipefail

OTP_PROVIDER="${OTP_PROVIDER:-auto}"
required=(SUPABASE_URL SUPABASE_ANON_KEY)
for key in "${required[@]}"; do
  [[ -n "${!key:-}" ]] || { echo "$key is required." >&2; exit 2; }
done
[[ "$SUPABASE_URL" =~ ^https:// ]] || { echo 'Production URLs must use HTTPS.' >&2; exit 2; }
if [[ -n "${STAGING_SUPABASE_URL:-}" && "${STAGING_SUPABASE_URL%/}" == "${SUPABASE_URL%/}" ]]; then
  echo 'Production and staging must be different Supabase projects.' >&2; exit 1
fi

status_code() {
  curl --silent --show-error --output /dev/null --write-out '%{http_code}' "$@"
}
fail() { echo "FAIL: $1" >&2; exit 1; }

if [[ "$OTP_PROVIDER" == "openwa" || -n "${OPENWA_BASE_URL:-}" ]]; then
  [[ -n "${OPENWA_BASE_URL:-}" ]] || { echo 'OPENWA_BASE_URL is required.' >&2; exit 2; }
  [[ -n "${OPENWA_API_KEY:-}" ]] || { echo 'OPENWA_API_KEY is required.' >&2; exit 2; }
  [[ "$OPENWA_BASE_URL" =~ ^https:// ]] || { echo 'Production URLs must use HTTPS.' >&2; exit 2; }
  [[ "$(status_code "$OPENWA_BASE_URL/api/health/ready")" == '200' ]] || fail 'OpenWA is not ready.'
  [[ "$(status_code "$OPENWA_BASE_URL/api/sessions")" == '401' ]] || fail 'OpenWA answers without an API key.'
  [[ "$(status_code -H "X-API-Key: $OPENWA_API_KEY" "$OPENWA_BASE_URL/api/sessions")" =~ ^2 ]] || fail 'OpenWA rejected the API key.'
elif [[ "$OTP_PROVIDER" == "meta" ]]; then
  echo 'Skipping OpenWA gateway checks (OTP_PROVIDER=meta with no OPENWA_BASE_URL failover).'
else
  echo 'Set OTP_PROVIDER=meta or provide OPENWA_BASE_URL and OPENWA_API_KEY.' >&2
  exit 2
fi

# Signup without proof of phone ownership must be absent (404) or refused (403).
# The probe body is invalid on purpose, so even an open gate creates nothing.
for function_name in phone-password-signup staging-direct-signup; do
  code="$(status_code -X POST -H "apikey: $SUPABASE_ANON_KEY" -H 'Content-Type: application/json' \
    -d '{"phone":"not-a-phone","password":"x","displayName":"x"}' "$SUPABASE_URL/functions/v1/$function_name")"
  [[ "$code" == '403' || "$code" == '404' ]] || fail "$function_name must be absent or disabled; got HTTP $code."
done

# Hosted Auth is configured in the dashboard, not by deploy.sh: verify it.
settings="$(curl --silent --show-error -H "apikey: $SUPABASE_ANON_KEY" "$SUPABASE_URL/auth/v1/settings")"
flag() { printf '%s' "$settings" | tr -d ' \n' | grep -o "\"$1\":\(true\|false\)" | head -n 1 | cut -d: -f2; }
[[ "$(flag email)" == 'false' ]] || fail 'Email sign-in is enabled; it bypasses WhatsApp phone verification.'
[[ "$(flag anonymous_users)" == 'false' ]] || fail 'Anonymous sign-ins are enabled.'
[[ "$(flag disable_signup)" == 'true' ]] || fail 'Direct signup is enabled; accounts must be created only by verify-whatsapp-otp.'
[[ "$(flag phone)" == 'true' ]] || fail 'Phone/password sign-in is disabled; existing users cannot log in.'

# Deleting an account requires a signed-in user.
code="$(status_code -X POST -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $SUPABASE_ANON_KEY" \
  -H 'Content-Type: application/json' -d '{}' "$SUPABASE_URL/functions/v1/delete-account")"
[[ "$code" == '401' ]] || fail "delete-account must be deployed and require a session; got HTTP $code."

rls_body="$(curl --silent --show-error -H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $SUPABASE_ANON_KEY" "$SUPABASE_URL/rest/v1/businesses?select=id&limit=1")"
[[ "$rls_body" == '[]' ]] || fail 'Anonymous user can read business rows.'

echo 'Production access checks passed.'
