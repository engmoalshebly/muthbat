import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isPlanLimitError, planLimitDetail, planLimitResponse } from "../../_shared/plan-limit.ts";

const limitError = {
  code: "PLN01",
  message: "plan_limit_reached",
  details: JSON.stringify({ metric: "customers", limit: 50, plan: "free" }),
  hint: "upgrade_plan",
};

Deno.test("a plan limit error is recognised by its SQLSTATE only", () => {
  assertEquals(isPlanLimitError(limitError), true);
  assertEquals(isPlanLimitError({ code: "54000", message: "plan_limit_reached" }), false);
  assertEquals(isPlanLimitError(new Error("plan_limit_reached")), false);
  assertEquals(isPlanLimitError(null), false);
});

Deno.test("plan limit details survive malformed or missing JSON", () => {
  assertEquals(planLimitDetail(limitError), { metric: "customers", limit: 50, plan: "free" });
  assertEquals(planLimitDetail({ code: "PLN01", details: "not json" }), {});
  assertEquals(planLimitDetail({ code: "PLN01" }), {});
});

Deno.test("a plan limit becomes a final 402 that names the metric", async () => {
  const response = planLimitResponse(new Request("https://functions.example.com"), limitError);
  assertEquals(response.status, 402);
  const body = await response.json();
  assertEquals(body.error.code, "plan_limit_reached");
  assertEquals(body.error.metric, "customers");
  assertEquals(body.error.limit, 50);
});
