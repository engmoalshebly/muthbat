import { createClient } from "npm:@supabase/supabase-js@2.112.3";
import { requireUser } from "../_shared/auth.ts";
import { optionsResponse } from "../_shared/cors.ts";
import { errorResponse, json, rateLimitResponse, readJson, requirePost } from "../_shared/http.ts";
import { passwordProofFailure } from "../_shared/password-proof.ts";
import { enforceRateLimits, RateLimitExceededError } from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";

// Changes the signed-in caller's own password. The caller proves it is still
// the account holder by entering the current password, so an unlocked phone
// alone is not enough. The password is set through the admin API, which ends
// every session of the account, the caller's included (seen on production:
// the caller's next refresh answers refresh_token_not_found). The app signs in
// again with the new password right after a successful change.
//
// With `verify_only: true` it only proves the current password and changes
// nothing; the app uses this to let the account holder reset a forgotten
// app-lock PIN. Both modes share one rate limit.
Deno.serve(async (request: Request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;
  try {
    const { user, accessToken } = await requireUser(request);
    const input = await readJson<{ current_password?: unknown; new_password?: unknown; verify_only?: unknown }>(request);
    const current = input?.current_password;
    const next = input?.new_password;
    const verifyOnly = input?.verify_only === true;
    if (typeof current !== "string" || current.length < 1 || current.length > 128 ||
        (!verifyOnly && typeof next !== "string")) {
      return errorResponse(request, 422, "invalid_request", "Current and new passwords are required.");
    }
    if (verifyOnly) {
      // No new password is involved.
    } else if (typeof next !== "string" || next.length < 8 || next.length > 128) {
      return errorResponse(request, 422, "weak_password", "The new password must be 8 to 128 characters.");
    }
    if (!verifyOnly && next === current) {
      return errorResponse(request, 422, "same_password", "The new password must differ from the current one.");
    }

    const admin = serviceClient();
    try {
      await enforceRateLimits([{ scope: "change-password-user", subjectKey: user.id, maxHits: 5, windowSeconds: 3600 }]);
    } catch (error) {
      if (error instanceof RateLimitExceededError) return rateLimitResponse(request, error.retryAfterSeconds);
      throw error;
    }

    const credentials = user.phone
      ? { phone: user.phone.startsWith("+") ? user.phone : `+${user.phone}`, password: current }
      : user.email
      ? { email: user.email, password: current }
      : null;
    if (!credentials) return errorResponse(request, 409, "password_not_available", "This account has no password sign-in.");
    const verifier = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data: proof, error: proofError } = await verifier.auth.signInWithPassword(credentials);
    if (proofError || proof.user?.id !== user.id) {
      return passwordProofFailure(request, proofError, "The current password is incorrect.");
    }
    // The proof created a throwaway session; revoke only that one.
    if (proof.session?.access_token) {
      await admin.auth.admin.signOut(proof.session.access_token, "local").catch(() => undefined);
    }

    if (verifyOnly) {
      const verified = json(request, { success: true, verified: true });
      verified.headers.set("Cache-Control", "no-store");
      return verified;
    }

    const { error: updateError } = await admin.auth.admin.updateUserById(user.id, { password: next as string });
    if (updateError) {
      if (/weak|pwned|password/i.test(updateError.message ?? "")) {
        return errorResponse(request, 422, "weak_password", "Choose a stronger password.");
      }
      throw updateError;
    }
    // Best effort: a stolen session elsewhere must not outlive the old password.
    await admin.auth.admin.signOut(accessToken, "others").catch(() => undefined);

    const response = json(request, { success: true });
    response.headers.set("Cache-Control", "no-store");
    return response;
  } catch (error) {
    if (error instanceof Error && error.message === "unauthorized") {
      return errorResponse(request, 401, "unauthorized", "Authentication required.");
    }
    if (error instanceof Error && error.message === "invalid_json") {
      return errorResponse(request, 422, "invalid_request", "Current and new passwords are required.");
    }
    return errorResponse(request, 500, "password_change_failed", "Unable to change the password. Try again.");
  }
});
