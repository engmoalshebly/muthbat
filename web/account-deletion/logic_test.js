import assert from "node:assert/strict";

const assertEquals = assert.equal;
const assertMatch = assert.match;
import { config } from "./config.js";
import { failureMessage, normalizePhone, phoneError, projectOrigin } from "./logic.js";

Deno.test("the same number signs in however it is typed", () => {
  for (const typed of ["771234567", "0771234567", "٠٧٧١ ٢٣٤ ٥٦٧", "+967 771-234-567", "00967771234567"]) {
    assertEquals(normalizePhone(typed, "+967"), "+967771234567");
  }
  assertEquals(normalizePhone("0501234567", "+966"), "+966501234567");
});

Deno.test("unusable phone numbers are refused before any request", () => {
  assertEquals(phoneError("771234567", "+967"), null);
  assertMatch(phoneError("", "+967"), /إدخال رقم الهاتف/);
  assertMatch(phoneError("77abc", "+967"), /غير صحيحة/);
  assertMatch(phoneError("12", "+967"), /مكتمل/);
  assertMatch(phoneError("1".repeat(20), "+967"), /مكتمل/);
});

Deno.test("messages never claim nothing was deleted when that is unknown", () => {
  const untouched = /لم يُحذف شيء/;
  assertMatch(failureMessage("sign-in", 400, "invalid_credentials"), untouched);
  assertMatch(failureMessage("sign-in", 0), untouched);
  assertMatch(failureMessage("sign-in", 429), /محاولات كثيرة/);
  assertMatch(failureMessage("delete", 403, "wrong_password"), untouched);
  assertMatch(failureMessage("delete", 429, "rate_limited"), /محاولات كثيرة/);
  // A dropped connection or a server fault may have deleted the account.
  assertEquals(untouched.test(failureMessage("delete", 0)), false);
  assertEquals(untouched.test(failureMessage("delete", 500, "account_deletion_failed")), false);
});

Deno.test("the page may only talk to the configured project", async () => {
  const origin = projectOrigin(config.supabaseUrl);
  assertMatch(origin, /^https:\/\/[a-z0-9]+\.supabase\.co$/);
  assertEquals(projectOrigin("http://example.com"), null);
  assertEquals(projectOrigin("not a url"), null);
  const html = await Deno.readTextFile(new URL("./index.html", import.meta.url));
  assertEquals(html.includes(`connect-src ${origin};`), true);
  assertEquals(html.includes("'unsafe-inline'"), false);
});

Deno.test("only a publishable key is shipped to browsers", () => {
  assertMatch(config.publishableKey, /^sb_publishable_/);
});
