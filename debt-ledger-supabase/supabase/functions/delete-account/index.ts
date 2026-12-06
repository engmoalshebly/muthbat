import { createClient } from "npm:@supabase/supabase-js@2.112.3";
import { requireUser } from "../_shared/auth.ts";
import { optionsResponse } from "../_shared/cors.ts";
import { errorResponse, json, readJson, requirePost } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase.ts";

// Permanently closes the caller's own account. The caller proves it is still
// the account holder by re-entering the password; the database function then
// removes personal data and the auth user is soft-deleted, which keeps the id
// that immutable ledger rows reference while erasing phone, email and sessions.
Deno.serve(async (request: Request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;
  try {
    const { user } = await requireUser(request);
    const input = await readJson<{ password?: unknown; confirm?: unknown }>(request);
    if (!input || input.confirm !== "DELETE_MY_ACCOUNT" || typeof input.password !== "string" ||
        input.password.length < 1 || input.password.length > 128) {
      return errorResponse(request, 422, "invalid_request", "Confirmation and password are required.");
    }

    const admin = serviceClient();
    const { error: limitError } = await admin.rpc("service_consume_rate_limit", {
      p_scope: "delete-account-user", p_subject_key: user.id, p_max_hits: 5, p_window_seconds: 3600,
    });
    if (limitError) return errorResponse(request, 429, "rate_limited", "Too many attempts. Try again later.");

    const credentials = user.phone
      ? { phone: user.phone.startsWith("+") ? user.phone : `+${user.phone}`, password: input.password }
      : user.email
      ? { email: user.email, password: input.password }
      : null;
    if (!credentials) return errorResponse(request, 409, "password_not_available", "This account has no password sign-in.");
    const verifier = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data: proof, error: proofError } = await verifier.auth.signInWithPassword(credentials);
    if (proofError || proof.user?.id !== user.id) {
      return errorResponse(request, 403, "wrong_password", "The password is incorrect.");
    }

    const { error: closeError } = await admin.rpc("service_close_user_account", { p_user_id: user.id });
    if (closeError) throw closeError;
    // Soft delete: the row keeps its id for financial records, loses its
    // phone/email/password, and every session and refresh token is revoked.
    const { error: deleteError } = await admin.auth.admin.deleteUser(user.id, true);
    if (deleteError) throw deleteError;

    const response = json(request, { success: true });
    response.headers.set("Cache-Control", "no-store");
    return response;
  } catch (error) {
    if (error instanceof Error && error.message === "unauthorized") {
      return errorResponse(request, 401, "unauthorized", "Authentication required.");
    }
    if (error instanceof Error && error.message === "invalid_json") {
      return errorResponse(request, 422, "invalid_request", "Confirmation and password are required.");
    }
    // Safe to retry: closing is idempotent and the auth user still exists.
    return errorResponse(request, 500, "account_deletion_failed", "Unable to delete the account. Try again.");
  }
});
