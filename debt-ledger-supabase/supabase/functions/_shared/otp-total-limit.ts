import type { EnvReader } from "./otp-provider.ts";

export const DEFAULT_OTP_PER_HOUR = 100;
export const DEFAULT_OTP_PER_DAY = 500;

function positiveInteger(value: string | undefined, fallback: number): number {
  const parsed = Number(value?.trim() || Number.NaN);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : fallback;
}

/**
 * How many codes may be sent to everyone together. The limits per phone and
 * per address do not stop someone who has many of both from spending the
 * message balance.
 *
 * Reaching a total stops sign-up and recovery for everyone until its window
 * ends, so raise OTP_MAX_PER_HOUR and OTP_MAX_PER_DAY before a campaign. A
 * missing or unreadable setting means the default, never no limit.
 */
export function otpTotalLimits(
  getEnv: EnvReader = (key) => Deno.env.get(key),
) {
  return [
    {
      scope: "auth-otp-request-total",
      subjectKey: "everyone",
      maxHits: positiveInteger(getEnv("OTP_MAX_PER_HOUR"), DEFAULT_OTP_PER_HOUR),
      windowSeconds: 3600,
    },
    {
      scope: "auth-otp-request-total-day",
      subjectKey: "everyone",
      maxHits: positiveInteger(getEnv("OTP_MAX_PER_DAY"), DEFAULT_OTP_PER_DAY),
      windowSeconds: 86400,
    },
  ];
}
