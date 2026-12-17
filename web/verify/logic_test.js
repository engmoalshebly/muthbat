import test from "node:test";
import assert from "node:assert/strict";
import {
  extractInitialCode,
  normalizeVerificationCode,
  verificationCodeError,
  verifyFailureMessage,
} from "./logic.js";

test("normalizeVerificationCode trims, removes spaces, and uppercases", () => {
  assert.equal(normalizeVerificationCode(" mth-2026 abcd "), "MTH-2026ABCD");
});

test("verificationCodeError validates format", () => {
  assert.ok(verificationCodeError(""));
  assert.ok(verificationCodeError("short"));
  assert.ok(verificationCodeError("BAD!CODE"));
  assert.equal(verificationCodeError("mth-2026-abcd1234"), "");
});

test("extractInitialCode reads query string and hash", () => {
  assert.equal(extractInitialCode("?code=abc-12345", ""), "ABC-12345");
  assert.equal(extractInitialCode("", "#code=xyz-98765"), "XYZ-98765");
  assert.equal(extractInitialCode("", ""), "");
});

test("verifyFailureMessage maps HTTP errors to Arabic messages", () => {
  assert.match(verifyFailureMessage(0, null), /الإنترنت/);
  assert.match(verifyFailureMessage(422, "invalid_code"), /غير صالح/);
  assert.match(verifyFailureMessage(429, "rate_limited"), /كثيرة/);
  assert.match(verifyFailureMessage(500, "unknown"), /تعذر التحقق/);
});
