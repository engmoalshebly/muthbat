import { currencySymbol, formatAmount, renderTemplate } from "../../_shared/automation-template.ts";
import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { corsHeaders } from "../../_shared/cors.ts";
import { requestAddress } from "../../_shared/request-address.ts";
import { rateLimitResponse } from "../../_shared/http.ts";
import { passwordProofFailure } from "../../_shared/password-proof.ts";
import { secondsUntilWindowEnds } from "../../_shared/rate-limit.ts";

Deno.test("cors fails closed when the request origin is not allowed", () => {
  const previous = Deno.env.get("ALLOWED_ORIGIN");
  Deno.env.set("ALLOWED_ORIGIN", "https://app.example.com");
  try {
    const headers = new Headers(corsHeaders(new Request("https://functions.example.com", {
      headers: { origin: "https://evil.example.com" },
    })));
    assertEquals(headers.get("Access-Control-Allow-Origin"), "");
  } finally {
    if (previous === undefined) Deno.env.delete("ALLOWED_ORIGIN");
    else Deno.env.set("ALLOWED_ORIGIN", previous);
  }
});

Deno.test("requestAddress prefers the edge-provided address", () => {
  const request = new Request("https://functions.example.com", {
    headers: {
      "cf-connecting-ip": "203.0.113.10",
      "x-real-ip": "198.51.100.10",
      "x-forwarded-for": "192.0.2.10",
    },
  });
  assertEquals(requestAddress(request), "203.0.113.10");
});

Deno.test("reminder templates drop variables the rule does not fill", () => {
  assertEquals(
    renderTemplate("مرحبًا {customer_name}، عليك {amount} {currency} خلال {sla_days} يوم.", {
      customer_name: "أحمد",
      amount: 500,
      currency: "YER",
    }),
    "مرحبًا أحمد، عليك 500 YER خلال يوم.",
  );
  assertEquals(renderTemplate("{constructor} {toString}", {}), "");
});

Deno.test("reminder amounts read the way the app shows them", () => {
  assertEquals(formatAmount(2000), "2,000");
  assertEquals(formatAmount(1050.5), "1,050.50");
  assertEquals(currencySymbol("YER"), "ر.ي");
  assertEquals(currencySymbol("EUR"), "EUR");
});

Deno.test("a blocked caller waits only until the current window ends", () => {
  // 10:59:30 inside an hourly window that started at 10:00.
  const now = Date.UTC(2026, 11, 19, 10, 59, 30);
  assertEquals(secondsUntilWindowEnds(3600, now), 30);
  assertEquals(secondsUntilWindowEnds(3600, Date.UTC(2026, 11, 19, 10, 0, 0)), 3600);
  assertEquals(secondsUntilWindowEnds(86400, Date.UTC(2026, 11, 19, 23, 0, 0)), 3600);
});

Deno.test("a rate-limit answer tells the app how long to wait", async () => {
  const response = rateLimitResponse(new Request("https://functions.example.com"), 125.2);
  assertEquals(response.status, 429);
  assertEquals(response.headers.get("Retry-After"), "126");
  const body = await response.json();
  assertEquals(body.error.code, "rate_limited");
  assertEquals(body.error.retryAfterSeconds, 126);
});

Deno.test("only refused credentials count as a wrong password", async () => {
  const request = new Request("https://functions.example.com");
  const code = async (error: Parameters<typeof passwordProofFailure>[1]) =>
    (await passwordProofFailure(request, error, "wrong").json()).error.code;
  assertEquals(await code({ status: 400, code: "invalid_credentials", message: "Invalid login credentials" }), "wrong_password");
  assertEquals(await code(null), "wrong_password");
  assertEquals(await code({ status: 429, code: "over_request_rate_limit", message: "Request rate limit reached" }), "rate_limited");
  assertEquals(await code({ status: 500, message: "Database error" }), "password_check_unavailable");
});
