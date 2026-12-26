import { optionsResponse } from "../_shared/cors.ts";
import { normalizeE164 } from "../_shared/crypto.ts";
import {
  errorResponse,
  json,
  rateLimitResponse,
  readJson,
  requirePost,
} from "../_shared/http.ts";
import {
  enforceRateLimits,
  RateLimitExceededError,
  requestAddress,
} from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";
import {
  deliverOtpWithFailover,
  resolveOtpProviders,
} from "../_shared/otp-provider.ts";
import { otpTotalLimits } from "../_shared/otp-total-limit.ts";

interface SendOtpRequest {
  phone: string;
  /** Ignored: older apps still send it. */
  appName?: string;
}

const OTP_APP_NAME = "مُثبَت";

/** Creates an OTP server-side and delivers it via Meta Cloud API (primary) and/or OpenWA. */
Deno.serve(async (request: Request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;

  try {
    const input = await readJson<SendOtpRequest>(request);
    if (
      !input || typeof input !== "object" || typeof input.phone !== "string"
    ) {
      return errorResponse(
        request,
        422,
        "invalid_phone",
        "Phone must be a valid E.164 number.",
      );
    }

    let phone: string;
    try {
      phone = normalizeE164(input.phone);
    } catch {
      return errorResponse(
        request,
        422,
        "invalid_phone",
        "Phone must be a valid E.164 number.",
      );
    }

    // Fail closed unless this project explicitly enables WhatsApp delivery.
    // This guard runs before rate-limit counters, challenge creation, or any
    // outbound request so old clients cannot trigger a message while disabled.
    if (Deno.env.get("WHATSAPP_OTP_ENABLED") !== "true") {
      return errorResponse(
        request,
        503,
        "otp_delivery_disabled",
        "WhatsApp verification is disabled.",
      );
    }

    const providers = resolveOtpProviders();
    if (providers.length === 0) {
      return errorResponse(
        request,
        503,
        "otp_delivery_unavailable",
        "OTP delivery is not configured.",
      );
    }

    try {
      await enforceRateLimits([
        {
          scope: "auth-otp-request-ip",
          subjectKey: requestAddress(request),
          maxHits: 10,
          windowSeconds: 3600,
        },
        {
          scope: "auth-otp-request-phone",
          subjectKey: phone,
          maxHits: 5,
          windowSeconds: 3600,
        },
        // Hourly limits alone still allow 120 messages a day to one number.
        {
          scope: "auth-otp-request-phone-day",
          subjectKey: phone,
          maxHits: 10,
          windowSeconds: 86400,
        },
        {
          scope: "auth-otp-request-ip-day",
          subjectKey: requestAddress(request),
          maxHits: 30,
          windowSeconds: 86400,
        },
      ]);
    } catch (error) {
      if (error instanceof RateLimitExceededError) {
        return rateLimitResponse(request, error.retryAfterSeconds);
      }
      throw error;
    }

    // Counted after the limits above, so a caller they refuse uses none of
    // the total. This caller did nothing wrong, so the answer is that sending
    // is unavailable, not that they tried too often.
    try {
      await enforceRateLimits(otpTotalLimits());
    } catch (error) {
      if (!(error instanceof RateLimitExceededError)) throw error;
      console.error(
        "WhatsApp OTP total limit reached; no codes are sent for",
        error.retryAfterSeconds,
        "seconds",
      );
      return errorResponse(
        request,
        503,
        "otp_delivery_unavailable",
        "OTP delivery is currently unavailable.",
      );
    }

    const admin = serviceClient();
    const { data: challenge, error: challengeError } = await admin.rpc(
      "service_request_whatsapp_otp",
      { p_phone: phone },
    );
    if (challengeError || !challenge) {
      // The database refuses a new code within 60 seconds of the last one.
      if (challengeError?.message.toLowerCase().includes("60 seconds")) {
        return rateLimitResponse(request, 60);
      }
      return errorResponse(
        request,
        400,
        "otp_request_failed",
        "Unable to create a verification code.",
      );
    }

    const revokeChallenge = async () => {
      await admin.rpc("service_revoke_whatsapp_otp", {
        p_challenge_id: challenge.challenge_id,
      });
    };
    // The name in the message is fixed on the server. Taking it from the
    // request let anyone send their own text, under this number, to any
    // phone ("Your bank: 123456 ...").
    const appName = OTP_APP_NAME;

    const result = await deliverOtpWithFailover({
      providers,
      phone,
      code: String(challenge.code),
      appName,
    });

    if (result.failures.length > 0) {
      console.error("WhatsApp OTP provider failure", {
        delivered: result.delivered,
        deliveredBy: result.provider ?? null,
        phoneLast4: phone.slice(-4),
        failures: result.failures.map((f) => ({
          provider: f.provider,
          status: f.status,
          category: f.category,
        })),
      });
    }

    if (!result.delivered) {
      await revokeChallenge().catch(() => undefined);
      const allUnreachable = result.failures.length > 0 &&
        result.failures.every((f) => f.networkError);
      return errorResponse(
        request,
        allUnreachable ? 503 : 502,
        allUnreachable ? "otp_delivery_unavailable" : "otp_delivery_failed",
        allUnreachable
          ? "OTP delivery is currently unavailable."
          : "OTP delivery failed. Please try again later.",
      );
    }

    return json(request, {
      success: true,
      challengeId: challenge.challenge_id,
      expiresInSeconds: 300,
    }, 201);
  } catch (error) {
    console.error(
      "send_whatsapp_otp_error",
      error instanceof Error ? error.message : "unknown_error",
    );
    return errorResponse(
      request,
      500,
      "internal_error",
      "Unable to send the verification code.",
    );
  }
});
