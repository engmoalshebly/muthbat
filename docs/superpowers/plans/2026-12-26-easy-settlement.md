# Easy settlement Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans (native execution, chosen because the tasks share interfaces).

**Goal:** Prefilled settlement for merchants, and payment notices with a receipt from customers.
**Architecture:** App-only prefill of `CreateLedgerEntrySheet`; new `payment_notices` table with two RPCs and one ledger trigger; the customer outbox gains a kind that also uploads a photo.
**Tech Stack:** Flutter 3.38.9, Riverpod, SQLCipher, Supabase Postgres, Deno edge functions.
**Spec:** ../specs/2026-12-26-easy-settlement-design.md

## Global Constraints
- No deployment to staging or production. A staging dry run must roll back.
- Arabic UI text. Amounts go through `Money`.
- The notice id is the entry's `client_request_id`.

## Review Focus
- A debt already part-paid: prefill is the remaining balance, not the debt.
- A balance in another currency than the store's: the page opens in that currency.
- Two members confirm the same notice: one entry.
- The photo fails after the notice was sent: the notice is not sent twice, and later requests are not held back.
- The photo file is not swept from the phone while it waits.

### Task 1: Prefilled payment
Files: `create_ledger_entry_sheet.dart`, `customer_ledger_screen.dart`, new `merchant/data/settlement_prefill.dart`; test `settlement_prefill_test.dart`.
Produces: `SettlementPrefill{amountText,currencyCode,description,paymentMethod,referenceNumber,noticeId}`, `SettlementPrefill.all(balance,currency)`, `.debt(entry,balance)` (null when nothing is owed); `CreateLedgerEntrySheet.open(prefill:)`.

### Task 2: Server
Files: migration `20261226150000_payment_notices.sql`, test `072_payment_notices.sql`.
Produces: `submit_payment_notice(p_client_request_id,p_business_customer_id,p_amount,p_currency_code,p_payment_method,p_reference_number,p_note,p_has_receipt) uuid`; `reject_payment_notice(p_notice_id,p_reason) void`.

### Task 3: Receipt upload
Files: `signed-document-upload`, `finalize-document-upload`, shared `document-upload.ts` (Dart) used by the sync engine and the outbox.
Produces: entity type `payment_notice`; `uploadDocument(client, entityType, entityId, path)`.

### Task 4: Customer side
Files: `features/payment_notices/` data and sheet, `customer_repository.dart`, `customer_outbox.dart`, statement screen, attachment sweep. Test `payment_notice_outbox_test.dart`.

### Task 5: Merchant side
Files: `features/payment_notices/` review screens, `merchant_repository.dart` (`noticeId`), customer page, home tile, notification routing. Test `payment_notice_review_test.dart`.

### Task 6: Verify
Analyzer, full Flutter suite in halves, edge unit tests, rolled-back staging run of the new and neighbouring pgTAP files, review of the diff.
