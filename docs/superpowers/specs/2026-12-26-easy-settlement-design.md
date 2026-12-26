# Easy settlement and customer payment notices

Approved by the owner in chat on 2026-12-26 (both parts; nothing goes to production).

## Why
Recording a payment means typing an amount the app already knows, and a customer who paid has no way to tell the store, with proof, inside the app.

## Merchant: quick settlement (app only, works offline)
- «سداد الكل» on the balance card of each currency the customer owes in. Hidden for archived customers and when nothing is owed.
- «سداد» on each debt that is still in effect. Prefills the smaller of the debt and the balance in its currency.
- Both open the existing payment page with amount, currency and description filled in, all editable. Nothing is saved until the merchant saves.
- The page says payments settle the oldest debts first; a payment is never tied to one debt.

## Customer: payment notice
- «أبلغ عن سداد» on the statement: amount (prefilled with what is owed), method, transfer number, note, one receipt photo.
- Saved on the phone, sent when online.
- The notice never changes the balance. A store member who may record payments (owner, admin, accountant, cashier) confirms it, which opens the prefilled payment page, or refuses it with a reason.
- The customer is notified either way. A confirmation uses the existing "payment recorded" notification.
- If the photo cannot be stored (for example the store's space is full) the notice still arrives and the customer is told.
- Linked customers only. The local notebook is out of scope.

## Exactly once
The payment entry carries the notice id as its `client_request_id`. `ledger_entries` is already unique on (business, client_request_id) and the create command returns the existing entry on a repeat, so double taps, two members and offline retries all end in one entry. A trigger on `ledger_entries` marks the notice confirmed and links the entry. The notice id is made by the server, so a customer cannot choose one.

## Approaches
1. A table of its own (chosen): typed amount, currency, status and entry link; visible to cashiers.
2. On top of shop requests: less code, but free text only, and owner/admin only.

## Limits
One photo per notice. At most 5 waiting notices per account. No customer cancel.
