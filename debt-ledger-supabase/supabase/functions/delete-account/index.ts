import { createClient } from "npm:@supabase/supabase-js@2.112.3";
import { requireUser } from "../_shared/auth.ts";
import { optionsResponse } from "../_shared/cors.ts";
import { forgetDaraiCustomer } from "../_shared/darai.ts";
import { errorResponse, json, rateLimitResponse, readJson, requirePost } from "../_shared/http.ts";
import { passwordProofFailure } from "../_shared/password-proof.ts";
import { enforceRateLimits, RateLimitExceededError } from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";

// Permanently closes the caller's own account. The caller proves it is still
// the account holder by re-entering the password; the database function then
// removes personal data and the auth user is soft-deleted, which keeps the id
// that immutable ledger rows reference while erasing phone, email and sessions.
type Admin = ReturnType<typeof serviceClient>;

/// Removes the avatar and store-logo files. Best effort: the account is
/// already closed, and a retry of the request reaches this step again.
async function removeStoredFiles(admin: Admin, userId: string, storeIds: string[]) {
  const targets = [
    { bucket: "avatars", folder: userId },
    ...storeIds.map((id) => ({ bucket: "business-assets", folder: `${id}/logo` })),
  ];
  for (const { bucket, folder } of targets) {
    try {
      const { data: files } = await admin.storage.from(bucket).list(folder, { limit: 1000 });
      const paths = (files ?? []).filter((f) => f.name).map((f) => `${folder}/${f.name}`);
      if (paths.length > 0) await admin.storage.from(bucket).remove(paths);
    } catch (error) {
      console.error(`[delete-account] could not remove ${bucket} files`, error);
    }
  }
}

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
    try {
      await enforceRateLimits([{ scope: "delete-account-user", subjectKey: user.id, maxHits: 5, windowSeconds: 3600 }]);
    } catch (error) {
      if (error instanceof RateLimitExceededError) return rateLimitResponse(request, error.retryAfterSeconds);
      throw error;
    }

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
      return passwordProofFailure(request, proofError, "The password is incorrect.");
    }
    // The proof created a throwaway session. Revoke it now: a refused
    // deletion (open balances) otherwise left one more live session behind.
    if (proof.session?.access_token) {
      await admin.auth.admin.signOut(proof.session.access_token, "local").catch(() => undefined);
    }

    // Closing a store cuts its linked customers off from their balances and
    // disputes, so the merchant must settle those first.
    const { data: blockers, error: blockerError } = await admin.rpc("service_account_deletion_blockers", {
      p_user_id: user.id,
    });
    if (blockerError) throw blockerError;
    const openBalances = Number(blockers?.open_balances ?? 0);
    const openDisputes = Number(blockers?.open_disputes ?? 0);
    if (openBalances > 0 || openDisputes > 0) {
      const blocked = json(request, {
        error: {
          code: "business_has_open_accounts",
          message: "Settle customer balances and open disputes before deleting the account.",
          open_balances: openBalances,
          open_disputes: openDisputes,
        },
      }, 409);
      blocked.headers.set("Cache-Control", "no-store");
      return blocked;
    }

    // Read before closing: closing clears logo_path but keeps owner_user_id.
    const { data: stores } = await admin.from("businesses").select("id").eq("owner_user_id", user.id);

    const { error: closeError } = await admin.rpc("service_close_user_account", { p_user_id: user.id });
    if (closeError) throw closeError;
    await removeStoredFiles(admin, user.id, (stores ?? []).map((s: { id: string }) => s.id));
    // Best effort too: Darai being down must not keep an account open.
    await forgetDaraiCustomer(user.id).catch((error) => {
      console.error("[delete-account] could not clear the assistant profile", error instanceof Error ? error.message : "");
    });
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
