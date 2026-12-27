# Production release gate

Production is a separate Supabase project and must never reuse the staging
project, staging secrets, test OTPs, or direct-signup bypass.

## Provisioning

1. Create the project with `deploy/production/create-project.sh` using a secure
   database password held by the deployment operator.
2. Record only the project ref in CI; keep the database password in the secret
   manager.
3. Configure a dedicated OpenWA production host and WhatsApp session over HTTPS.
4. Run `deploy/production/deploy.sh` from a controlled runner with
   `SUPABASE_PROJECT_REF`, `CONFIRM_PRODUCTION_PROJECT_REF` (the same value,
   restated) and `STAGING_PROJECT_REF` (must differ). The script refuses to run
   otherwise, removes any deployed `phone-password-signup` /
   `staging-direct-signup`, and requires `NOTIFICATION_WORKER_SECRET`.
5. Configure hosted Auth in the dashboard (the script does not push it): email
   provider off, anonymous sign-ins off, direct signup off, phone provider on.
6. Run `deploy/production/verify-access.sh`; it is read-only and must pass
   before any release build points at the project.

## Release build inputs

- GitHub `production` environment secrets: `SUPABASE_URL`, `SUPABASE_ANON_KEY`,
  `SENTRY_DSN`, `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEY_ALIAS`,
  `ANDROID_KEY_PASSWORD`, `ANDROID_STORE_PASSWORD`. The build fails if
  `SUPABASE_URL` equals the staging project in `mobile/config/supabase.cloud.json`.
- The assistant is hidden unless `DARAI_BASE_URL`, `DARAI_CHANNEL_ID` and
  `DARAI_APP_ID` are passed as `--dart-define`; production
  never accepts the development chat server.
- `assistant-identity` and the `DARAI_CHANNEL_SECRET` function secret must be on
  the project before that build is distributed: signed-in users reach the
  assistant only through them. The privacy page must be the current one, since
  a merchant's name, phone and photo go to Darai with their first question.
- The OpenWA host runs with `STORE_OUTGOING_MESSAGE_BODY=false` (set by
  `docker-compose.staging.yml`) so OTP texts are not kept at rest.

## Account deletion

`delete-account` (JWT + password re-entry) calls
`service_close_user_account`, then soft-deletes the auth user. Ledger and
journal rows are immutable and stay; the profile is anonymised, owned stores
are closed, the customer identity is unlinked, and devices, tokens,
notifications and sync state are deleted. Audit-log copies of earlier store
details are retained.

## Required evidence before go-live

- Fresh migration application and `supabase db lint` pass in a production-like
  disposable project.
- pgTAP and Edge HTTP integration tests pass.
- Two real test accounts cannot read or mutate one another's tenant data.
- OTP expiry, replay, rate limiting, and OpenWA session recovery are verified.
- A backup is restored into a disposable project and the reconciliation checks
  pass.
- The mobile AAB is signed with the production upload key and has no debug
  signing configuration.

Production deployment is intentionally fail-closed when a required secret is
missing or when the environment is not explicitly `prod`.
