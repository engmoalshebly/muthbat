# Supabase Edge Functions — Debt Ledger MVP

Production-ready Edge Functions implemented under Deno runtime with full TypeScript typing, CORS preflight handling, rate limiting, and least-privilege security:

1. **`bootstrap-user-contact`**
   - Normalizes verified user phone to E.164.
   - Computes HMAC-SHA256 hash for secure lookups.
   - Encrypts phone with AES-256-GCM.
   - Stores contact record in `private.customer_contacts`.

2. **`customer-directory`**
   - Merchant-facing secure directory lookup.
   - Prevents phone enumeration via rate limiting.
   - Creates unregistered customer records if absent.
   - Links customer to business via `add_business_customer` and optionally `request_customer_link`.

3. **`member-invite`**
   - Retired: answers `410 feature_disabled`. Staff are invited through the
     `invite_store_member` / `respond_store_invite` database functions.

3. **`notebook-backup`**
   - Saves and reads the opt-in cloud copy of a device notebook.
   - Encrypts with a key derived from `PHONE_ENCRYPTION_KEY`, bound to the account.

3. **`assistant-identity`**
   - Signs a 14-minute token holding the caller's account number, for the app's connection to Darai.
   - With `share_profile: true` writes the caller's own profile in Darai: a merchant's name, phone and photo, or a customer's name.
   - Needs `DARAI_CHANNEL_SECRET`; answers 503 without it. `delete-account` uses the same secret to clear that profile.

3. **`signed-document-upload`**
   - Creates temporary signed upload sessions for `ledger-documents`.
   - Validates MIME type and max size (10 MiB).

4. **`finalize-document-upload`**
   - Verifies SHA-256 digest and actual byte size.
   - Inserts file metadata into `public.files` and associates it with a ledger entry, a dispute message, a payment notice or a store cash entry.

5. **`generate-statement`**
   - Generates authoritative statement snapshots via `create_statement` RPC.
   - Renders structured multi-page PDF documents with financial summaries and transaction item tables using `pdf-lib`.
   - Uploads to private `statements` bucket and locks SHA-256 fingerprint in `public.statements`.
   - Returns temporary signed download URL.

6. **`verify-statement`**
   - Public rate-limited endpoint for instant statement validation.
   - Validates statement verification code (`ST-XXXX`), period, currency, closing balance, and SHA-256 document hash without leaking PII.

7. **`process-automation-rules`**
   - Background worker for evaluating due/overdue debt rules and dispute SLAs.
   - Business timezone-aware sending window enforcement.
   - Idempotent run execution with `automation_runs`.
   - Dispatches in-app notifications and reminder records.

8. **`process-notification-outbox`**
   - Background push worker claiming batches with `service_claim_notification_batch`.
   - Android production delivery through **FCM HTTP v1**, renewable service-account OAuth, per-device retries and invalid-token retirement.
   - Both scheduled workers require `NOTIFICATION_WORKER_SECRET` in `x-worker-secret`; user JWTs do not authorize them.
   - Respects account notification preferences; skipped in-app delivery is not reported as push success.
   - Records all attempts in `private.notification_delivery_attempts`.
