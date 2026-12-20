import { json } from "./http.ts";

/** SQLSTATE raised by private.assert_plan_capacity when a plan limit is hit. */
export const PLAN_LIMIT_SQLSTATE = "PLN01";

export type PlanLimitDetail = { metric?: string; limit?: number; plan?: string };

export function isPlanLimitError(error: unknown): boolean {
  return typeof error === "object" && error !== null && "code" in error &&
    String((error as { code: unknown }).code) === PLAN_LIMIT_SQLSTATE;
}

export function planLimitDetail(error: unknown): PlanLimitDetail {
  const raw = typeof error === "object" && error !== null && "details" in error
    ? (error as { details: unknown }).details
    : null;
  if (typeof raw !== "string") return {};
  try {
    const parsed = JSON.parse(raw);
    return typeof parsed === "object" && parsed !== null ? parsed as PlanLimitDetail : {};
  } catch {
    return {};
  }
}

/**
 * 402 so the app treats it as final (no retry loop) and can offer an upgrade.
 * The body carries the metric and limit because the functions client only
 * exposes the body.
 */
export function planLimitResponse(request: Request, error: unknown): Response {
  const detail = planLimitDetail(error);
  return json(request, {
    error: {
      code: "plan_limit_reached",
      message: "وصلت إلى حد خطتك الحالية. يمكنك الترقية لإضافة المزيد.",
      metric: detail.metric ?? null,
      limit: detail.limit ?? null,
      plan: detail.plan ?? null,
    },
  }, 402);
}
