import { assertEquals, assertRejects } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  canAttachStoreCashReceipt,
  linkReceiptOrDiscard,
  linkStoreCashReceipt,
  mayAttachStoreCashReceipt,
  storeCashFileOwner,
} from "../../_shared/store-cash-receipt.ts";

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

Deno.test("a cleanup that throws does not replace the outcome of the link", async () => {
  const lost = { ...steps({ data: null, error: null }), deleteFile: () => Promise.reject(new Error("row")) };
  assertEquals(await linkReceiptOrDiscard(lost), false);
  assertEquals(lost.calls, ["link"]);

  const failed = {
    ...steps({ data: null, error: new Error("link_failed") }),
    removeObject: () => Promise.reject(new Error("object")),
  };
  await assertRejects(() => linkReceiptOrDiscard(failed), Error, "link_failed");
  assertEquals(failed.calls, ["link", "deleteFile"]);
});

type Answer = { data?: unknown; error?: unknown };

/**
 * A client that records every query as the list of its calls, and answers by
 * "verb table", with no data and no error unless told otherwise.
 */
function fakeClient(answers: Record<string, Answer> = {}) {
  const queries: unknown[][][] = [];
  const from = (table: string) => {
    const query: unknown[][] = [["from", table]];
    queries.push(query);
    let verb = "select";
    const answer = () => Promise.resolve({ data: null, error: null, ...answers[`${verb} ${table}`] });
    const record = (...call: unknown[]) => {
      query.push(call);
      return chain;
    };
    const chain: Record<string, unknown> = {
      select: (columns: string) => record("select", columns),
      eq: (column: string, value: unknown) => record("eq", column, value),
      is: (column: string, value: unknown) => record("is", column, value),
      update: (values: unknown) => {
        verb = "update";
        return record("update", values);
      },
      delete: () => {
        verb = "delete";
        return record("delete");
      },
      single: () => {
        query.push(["single"]);
        return answer();
      },
      maybeSingle: () => {
        query.push(["maybeSingle"]);
        return answer();
      },
      // A query with neither is awaited as it stands.
      then: (resolve: (value: unknown) => void, reject: (reason: unknown) => void) => answer().then(resolve, reject),
    };
    return chain;
  };
  const storage = {
    from: (bucket: string) => ({
      remove: (paths: string[]) => {
        queries.push([["storage", bucket], ["remove", paths]]);
        return Promise.resolve({ data: null, error: null });
      },
    }),
  };
  return { queries, from, storage };
}

const entryRow = { business_id: "store-id", ...entry };

Deno.test("permission is read from the entry and the caller's membership of its store", async () => {
  const fake = fakeClient({
    "select store_cash_entries": { data: entryRow },
    "select business_members": { data: member("cashier") },
  });
  assertEquals(await canAttachStoreCashReceipt(fake, recorder, "entry-id"), true);
  assertEquals(fake.queries, [
    [
      ["from", "store_cash_entries"],
      ["select", "business_id,created_by_user_id,voided_at,receipt_file_id"],
      ["eq", "id", "entry-id"],
      ["maybeSingle"],
    ],
    [
      ["from", "business_members"],
      ["select", "role,status"],
      ["eq", "business_id", "store-id"],
      ["eq", "user_id", recorder],
      ["maybeSingle"],
    ],
  ]);
});

Deno.test("a missing entry refuses, and a failed read is an error, not a refusal", async () => {
  const owner = { data: member("owner") };
  const missing = fakeClient({ "select business_members": owner });
  assertEquals(await canAttachStoreCashReceipt(missing, recorder, "entry-id"), false);
  for (
    const answers of [
      { "select store_cash_entries": { data: entryRow, error: new Error("read") }, "select business_members": owner },
      { "select store_cash_entries": { data: entryRow }, "select business_members": { ...owner, error: new Error("read") } },
    ] as Record<string, Answer>[]
  ) {
    await assertRejects(() => canAttachStoreCashReceipt(fakeClient(answers), recorder, "entry-id"), Error, "read");
  }
});

Deno.test("the file belongs to the entry's store and to no customer", async () => {
  const fake = fakeClient({ "select store_cash_entries": { data: { business_id: "store-id" } } });
  assertEquals(await storeCashFileOwner(fake, "entry-id"), { businessId: "store-id", customerId: null });
  assertEquals(fake.queries, [[
    ["from", "store_cash_entries"],
    ["select", "business_id"],
    ["eq", "id", "entry-id"],
    ["single"],
  ]]);
  await assertRejects(() => storeCashFileOwner(fakeClient(), "entry-id"), Error, "store_cash_entry_not_found");
});

const upload = { entryId: "entry-id", fileId: "file-id", bucketId: "ledger-documents", objectPath: "a/b.jpg" };
const linkQuery = [
  ["from", "store_cash_entries"],
  ["update", { receipt_file_id: "file-id", has_receipt: true }],
  ["eq", "id", "entry-id"],
  ["is", "receipt_file_id", null],
  ["is", "voided_at", null],
  ["select", "id"],
  ["maybeSingle"],
];

Deno.test("the link fills only a live entry that has no receipt", async () => {
  const fake = fakeClient({ "update store_cash_entries": { data: { id: "entry-id" } } });
  assertEquals(await linkStoreCashReceipt(fake, upload), true);
  assertEquals(fake.queries, [linkQuery]);
});

Deno.test("when no row is linked, that file and that object are discarded", async () => {
  const fake = fakeClient();
  assertEquals(await linkStoreCashReceipt(fake, upload), false);
  assertEquals(fake.queries, [
    linkQuery,
    [["from", "files"], ["delete"], ["eq", "id", "file-id"]],
    [["storage", "ledger-documents"], ["remove", ["a/b.jpg"]]],
  ]);
});
