import type { User } from "npm:@supabase/supabase-js@2.112.3";
import { requireUser, type AuthenticatedRequest } from "../_shared/auth.ts";
import { optionsResponse } from "../_shared/cors.ts";
import { daraiConfigured, type DaraiProfile, IDENTITY_SECONDS, MAX_PHOTO_BYTES, saveDaraiProfile, signIdentity } from "../_shared/darai.ts";
import { errorResponse, json, rateLimitResponse, readJson, requirePost } from "../_shared/http.ts";
import { enforceRateLimits, RateLimitExceededError } from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";

// Connects the caller to the assistant as themselves. Every connection asks
// for a token, which holds the account number and nothing else. With
// `share_profile: true`, sent only when the person asks something, it also
// gives Darai the caller's own details: a merchant's name, phone and photo,
// and a customer's name. Never their customers, balances or anyone else's data.

/** What the app and the database call someone who has not given a name. */
const STAND_INS = new Set(["", "حسابي", "حساب العميل", "مستخدم", "التاجر"]);

function ownName(...names: unknown[]): string | undefined {
  return names.map((name) => typeof name === "string" ? name.trim() : "").find((name) => !STAND_INS.has(name));
}

async function ownsStore(userId: string): Promise<boolean> {
  const { data, error } = await serviceClient().from("businesses").select("id").eq("owner_user_id", userId).limit(1);
  if (error) throw error;
  return data.length > 0;
}

async function ownProfile(user: User, client: AuthenticatedRequest["client"]): Promise<DaraiProfile> {
  const { data, error } = await client.from("profiles")
    .select("display_name, customer_display_name, avatar_path, user_type").eq("id", user.id).single();
  if (error) throw error;
  // As in the app: whoever opened a store is a merchant, however they signed up.
  if (data.user_type !== "merchant" && !await ownsStore(user.id)) {
    return { name: ownName(data.customer_display_name, data.display_name) };
  }
  const phone = `+${(user.phone ?? "").replace(/^\+/, "")}`;
  const profile: DaraiProfile = {
    name: ownName(data.display_name),
    phone: /^\+[1-9][0-9]{6,14}$/.test(phone) ? phone : undefined,
  };
  if (typeof data.avatar_path === "string" && data.avatar_path.startsWith(`${user.id}/`)) {
    const { data: photo, error: unread } = await client.storage.from("avatars").download(data.avatar_path);
    // Sending no photo erases the one Darai has, so only a photo that is gone
    // counts as none. After any other failure the app tries again.
    if (unread && (unread as { statusCode?: string }).statusCode !== "404") throw unread;
    if (photo && photo.size > 0 && photo.size <= MAX_PHOTO_BYTES) profile.photo = await photo.arrayBuffer();
  }
  return profile;
}

Deno.serve(async (request: Request) => {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;
  try {
    const { user, client } = await requireUser(request);
    const input = await readJson<{ share_profile?: unknown }>(request);
    if (!daraiConfigured()) {
      return errorResponse(request, 503, "assistant_identity_unavailable", "The assistant is not set up on this server.");
    }
    await enforceRateLimits([{ scope: "assistant-identity-user", subjectKey: user.id, maxHits: 120, windowSeconds: 3600 }]);

    let result: Record<string, unknown>;
    if (input?.share_profile === true) {
      await saveDaraiProfile(user.id, await ownProfile(user, client));
      result = { shared: true };
    } else {
      result = { token: await signIdentity(user.id), expires_in: IDENTITY_SECONDS };
    }
    const response = json(request, result);
    response.headers.set("Cache-Control", "no-store");
    return response;
  } catch (error) {
    if (error instanceof RateLimitExceededError) return rateLimitResponse(request, error.retryAfterSeconds);
    if (error instanceof Error && error.message === "unauthorized") {
      return errorResponse(request, 401, "unauthorized", "Authentication required.");
    }
    if (error instanceof Error && error.message === "invalid_json") {
      return errorResponse(request, 422, "invalid_request", "A JSON body is required.");
    }
    // The message only: errors here never quote the name, phone or secret.
    console.error("[assistant-identity]", error instanceof Error ? error.message : "database request failed");
    return errorResponse(request, 502, "assistant_unavailable", "The assistant could not be reached.");
  }
});
