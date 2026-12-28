import { assertEquals, assertRejects } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { linkReceiptOrDiscard, mayAttachStoreCashReceipt } from "../../_shared/store-cash-receipt.ts";

const recorder = "recorder-user";
const other = "other-user";
const entry = { created_by_user_id: recorder, voided_at: null, receipt_file_id: null };
const member = (role: string, status = "active") => ({ role, status });

Deno.test("a cashier attaches a receipt to the entry they recorded", () => {
  assertEquals(mayAttachStoreCashReceipt(entry, member("cashier"), recorder), true);
});

Deno.test("an owner, admin or accountant attaches to another's entry", () => {
  for (const role of ["owner", "admin", "accountant"]) {
    assertEquals(mayAttachStoreCashReceipt(entry, member(role), other), true, role);
  }
});

Deno.test("another cashier, an outsider or a lapsed recorder is refused", () => {
  assertEquals(mayAttachStoreCashReceipt(entry, member("cashier"), other), false);
  assertEquals(mayAttachStoreCashReceipt(entry, null, recorder), false);
  assertEquals(mayAttachStoreCashReceipt(entry, member("cashier", "suspended"), recorder), false);
  assertEquals(mayAttachStoreCashReceipt(entry, member("owner", "revoked"), other), false);
  assertEquals(mayAttachStoreCashReceipt(entry, member("viewer"), recorder), false);
});

Deno.test("an entry that is cancelled, has a receipt or is unknown takes none", () => {
  const voided = { ...entry, voided_at: "2026-12-28T10:00:00Z" };
  const filled = { ...entry, receipt_file_id: "file-id" };
  for (const closed of [voided, filled, null]) {
    assertEquals(mayAttachStoreCashReceipt(closed, member("cashier"), recorder), false);
    assertEquals(mayAttachStoreCashReceipt(closed, member("owner"), other), false);
  }
});

/** Records which steps ran; the link and the row delete answer as told. */
function steps(link: { data: unknown; error: unknown }, deleteError: unknown = null) {
  const calls: string[] = [];
  return {
    calls,
    link: () => {
      calls.push("link");
      return Promise.resolve(link);
    },
    deleteFile: () => {
      calls.push("deleteFile");
      return Promise.resolve({ error: deleteError });
    },
    removeObject: () => {
      calls.push("removeObject");
      return Promise.resolve({ error: null });
    },
  };
}

Deno.test("a linked receipt is kept", async () => {
  const fake = steps({ data: { id: "entry-id" }, error: null });
  assertEquals(await linkReceiptOrDiscard(fake), true);
  assertEquals(fake.calls, ["link"]);
});

Deno.test("a lost race discards the file row, then the object", async () => {
  const fake = steps({ data: null, error: null });
  assertEquals(await linkReceiptOrDiscard(fake), false);
  assertEquals(fake.calls, ["link", "deleteFile", "removeObject"]);
});

Deno.test("a failed link discards the upload and reports the error", async () => {
  const fake = steps({ data: null, error: new Error("link_failed") });
  await assertRejects(() => linkReceiptOrDiscard(fake), Error, "link_failed");
  assertEquals(fake.calls, ["link", "deleteFile", "removeObject"]);

  const thrown = { ...steps({ data: null, error: null }), link: () => Promise.reject(new Error("offline")) };
  await assertRejects(() => linkReceiptOrDiscard(thrown), Error, "offline");
  assertEquals(thrown.calls, ["deleteFile", "removeObject"]);
});

Deno.test("the object stays when its file row cannot be deleted", async () => {
  // The foreign key refuses when the link did land and only its reply was lost.
  const fake = steps({ data: null, error: null }, { code: "23503" });
  assertEquals(await linkReceiptOrDiscard(fake), false);
  assertEquals(fake.calls, ["link", "deleteFile"]);
});
