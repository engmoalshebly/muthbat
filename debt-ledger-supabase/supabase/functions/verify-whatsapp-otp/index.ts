import { optionsResponse } from "../_shared/cors.ts";
import { normalizeE164 } from "../_shared/crypto.ts";
import { errorResponse, json, rateLimitResponse, readJson, requirePost } from "../_shared/http.ts";
import { enforceRateLimits, RateLimitExceededError, requestAddress } from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";

interface VerifyOtpRequest {
  challengeId: string;
  code: string;
  phone: string;
  password?: string;
  displayName?: string;
  userType?: "merchant" | "customer";
  /** check_recovery: proves the code and the account before the app asks
   * for a new password. It changes nothing and does not consume the code. */
  action: "signup" | "recovery" | "check_recovery";
}

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

// Mutates an account only after atomically consuming a server-side OTP.
Deno.serve(async (request: Request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;

  try {
    const input = await readJson<VerifyOtpRequest>(request);
    if (
      !input ||
      typeof input !== "object" ||
      typeof input.challengeId !== "string" ||
      !UUID_PATTERN.test(input.challengeId) ||
      typeof input.code !== "string" ||
      !/^\d{6}$/.test(input.code.trim()) ||
      typeof input.phone !== "string" ||
      !["signup", "recovery", "check_recovery"].includes(input.action) ||
      (input.action !== "check_recovery" &&
        (typeof input.password !== "string" || input.password.length < 8 || input.password.length > 128))
    ) {
      return errorResponse(request, 422, "invalid_request", "Verification data or password is invalid.");
    }

    let phone: string;
    try { phone = normalizeE164(input.phone); }
    catch { return errorResponse(request, 422, "invalid_phone", "Phone must be a valid E.164 number."); }

    try {
      await enforceRateLimits([
        { scope: "auth-otp-verify-ip", subjectKey: requestAddress(request), maxHits: 20, windowSeconds: 3600 },
        { scope: "auth-otp-verify-phone", subjectKey: phone, maxHits: 10, windowSeconds: 3600 },
        { scope: "auth-otp-verify-phone-day", subjectKey: phone, maxHits: 30, windowSeconds: 86400 },
      ]);
    } catch (error) {
      if (error instanceof RateLimitExceededError) return rateLimitResponse(request, error.retryAfterSeconds);
      throw error;
    }

    const admin = serviceClient();
    if (input.action === "check_recovery") {
      const { data: valid, error: checkError } = await admin.rpc("service_check_whatsapp_otp", {
        p_challenge_id: input.challengeId,
        p_code: input.code.trim(),
        p_phone: phone,
      });
      if (checkError || valid !== true) return errorResponse(request, 400, "invalid_otp", "The verification code is invalid or expired.");
      const { data: users, error: usersError } = await admin.rpc("service_find_auth_user_by_phone", { p_phone: phone });
      if (usersError) throw usersError;
      if (!Array.isArray(users) || !users[0]?.user_id) {
        return errorResponse(request, 400, "recovery_unavailable", "Account recovery is unavailable for this phone number.");
      }
      return json(request, { success: true, action: input.action }, 200);
    }

    const { data: valid, error: verifyError } = await admin.rpc("service_verify_whatsapp_otp", {
      p_challenge_id: input.challengeId,
      p_code: input.code.trim(),
      p_phone: phone,
    });
    if (verifyError || valid !== true) return errorResponse(request, 400, "invalid_otp", "The verification code is invalid or expired.");

    // From here the code is used up. If the account step fails on this
    // side, hand the code back so the person can retry with it.
    const releaseCode = async () => {
      const { error } = await admin.rpc("service_release_whatsapp_otp", { p_challenge_id: input.challengeId });
      if (error) console.error("verify_whatsapp_otp_release_failed", error.message);
    };

    const { data: users, error: usersError } = await admin.rpc("service_find_auth_user_by_phone", { p_phone: phone });
    if (usersError) {
      await releaseCode();
      throw usersError;
    }
    const existingUserId = Array.isArray(users) ? (users[0]?.user_id as string | undefined) : undefined;

    if (input.action === "signup") {
      if (existingUserId) return errorResponse(request, 409, "account_exists", "An account already exists for this phone number.");

      const displayName = typeof input.displayName === "string" ? input.displayName.trim() : "New User";
      if (displayName.length < 2 || displayName.length > 120) {
        return errorResponse(request, 422, "invalid_display_name", "Display name must be between 2 and 120 characters.");
      }

      const { error } = await admin.auth.admin.createUser({
        phone,
        password: input.password!,
        phone_confirm: true,
        user_metadata: {
          display_name: displayName,
          user_type: input.userType === "customer" ? "customer" : "merchant",
        },
      });
      if (error) {
        await releaseCode();
        throw error;
      }
    } else {
      if (!existingUserId) return errorResponse(request, 400, "recovery_unavailable", "Account recovery is unavailable for this phone number.");

      const { data: existing, error: existingError } = await admin.auth.admin.getUserById(existingUserId);
      if (existingError || !existing.user) {
        await releaseCode();
        throw existingError ?? new Error("account_unavailable");
      }
      const { error } = await admin.auth.admin.updateUserById(existingUserId, {
        password: input.password!,
        phone_confirm: true,
        // Only the successfully consumed server OTP can upgrade a bypassed account.
        app_metadata: { ...existing.user.app_metadata, phone_verification_bypassed: false },
      });
      if (error) {
        await releaseCode();
        throw error;
      }

      // A reset must lock out whoever else holds a session (a stolen phone, a
      // leaked password): every refresh token of the account is revoked, so
      // other devices stop within the access-token expiry (15 minutes). The
      // client then signs in with the new password for a fresh session.
      const { error: revokeError } = await admin.rpc("service_revoke_user_sessions", { p_user_id: existingUserId });
      if (revokeError) {
        console.error("verify_whatsapp_otp_revoke_sessions_failed", revokeError.message);
        return errorResponse(request, 500, "sessions_not_revoked", "The password changed, but other sessions could not be signed out.");
      }
    }

    return json(request, { success: true, action: input.action }, 200);
  } catch (error) {
    console.error("verify_whatsapp_otp_error", error instanceof Error ? error.message : "unknown_error");
    return errorResponse(request, 500, "internal_error", "Unable to complete verification.");
  }
});
