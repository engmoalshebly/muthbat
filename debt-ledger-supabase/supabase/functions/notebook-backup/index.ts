import { requireUser } from "../_shared/auth.ts";
import { optionsResponse } from "../_shared/cors.ts";
import { errorResponse, json, rateLimitResponse, readJson, requirePost } from "../_shared/http.ts";
import { enforceRateLimits, RateLimitExceededError } from "../_shared/rate-limit.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { decryptBackup, encryptBackup, fromBase64, fromBytea, toBase64, toBytea } from "./backup_crypto.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** Compressed size. A notebook of tens of thousands of entries fits. */
const MAX_BYTES = 4 * 1024 * 1024;
const MAX_BASE64 = Math.ceil(MAX_BYTES / 3) * 4;

type SaveInput = {
  action: "save";
  deviceId: string;
  deviceName?: string;
  fingerprint: string;
  notebookCount: number;
  entryCount: number;
  content: string;
};
type ReadInput = { action: "read"; backupId: string };

function masterKey(version: number): string {
  const current = Number(Deno.env.get("PHONE_KEY_VERSION") ?? "1");
  const value = version === current
    ? Deno.env.get("PHONE_ENCRYPTION_KEY")
    : Deno.env.get(`PHONE_ENCRYPTION_KEY_V${version}`);
  if (!value || value.startsWith("CHANGE_ME")) throw new Error("missing_backup_key");
  return value;
}

const count = (value: unknown, min: number, max: number): value is number =>
  Number.isInteger(value) && (value as number) >= min && (value as number) <= max;

export async function handler(request: Request): Promise<Response> {
  const preflight = optionsResponse(request);
  if (preflight) return preflight;
  const methodError = requirePost(request);
  if (methodError) return methodError;
  try {
    const { user } = await requireUser(request);
    if (Number(request.headers.get("content-length") ?? "0") > MAX_BASE64 + 4096) {
      return errorResponse(request, 413, "backup_too_large", "The notebook copy is too large.");
    }
    const input = await readJson<SaveInput | ReadInput>(request);
    const admin = serviceClient();

    if (input?.action === "save") {
      if (typeof input.content === "string" && input.content.length > MAX_BASE64) {
        return errorResponse(request, 413, "backup_too_large", "The notebook copy is too large.");
      }
      if (
        !UUID.test(input.deviceId ?? "") || !/^[0-9a-f]{64}$/.test(input.fingerprint ?? "") ||
        !count(input.notebookCount, 1, 1000) || !count(input.entryCount, 0, 10_000_000) ||
        typeof input.content !== "string" || !/^[A-Za-z0-9+/]+={0,2}$/.test(input.content) ||
        (input.deviceName !== undefined && typeof input.deviceName !== "string")
      ) return errorResponse(request, 422, "invalid_request", "Invalid notebook copy.");
      await enforceRateLimits([
        { scope: "notebook-backup-save", subjectKey: user.id, maxHits: 60, windowSeconds: 3600 },
      ]);
      const version = Number(Deno.env.get("PHONE_KEY_VERSION") ?? "1");
      const sealed = await encryptBackup(fromBase64(input.content), user.id, masterKey(version));
      const { data, error } = await admin.rpc("service_save_notebook_backup", {
        p_user_id: user.id,
        p_device_id: input.deviceId,
        p_device_name: (input.deviceName ?? "").trim().slice(0, 80),
        p_fingerprint: input.fingerprint,
        p_notebook_count: input.notebookCount,
        p_entry_count: input.entryCount,
        p_ciphertext: toBytea(sealed),
        p_key_version: version,
      });
      if (error) throw error;
      return json(request, { savedAt: data });
    }

    if (input?.action === "read") {
      if (!UUID.test(input.backupId ?? "")) {
        return errorResponse(request, 422, "invalid_request", "Invalid backup id.");
      }
      await enforceRateLimits([
        { scope: "notebook-backup-read", subjectKey: user.id, maxHits: 30, windowSeconds: 3600 },
      ]);
      const { data, error } = await admin.rpc("service_read_notebook_backup", {
        p_user_id: user.id,
        p_backup_id: input.backupId,
      });
      if (error) throw error;
      const row = data?.[0];
      if (!row) return errorResponse(request, 404, "backup_not_found", "Backup not found.");
      const content = await decryptBackup(fromBytea(row.ciphertext), user.id, masterKey(row.key_version));
      const response = json(request, { content: toBase64(content), fingerprint: row.fingerprint });
      response.headers.set("Cache-Control", "no-store");
      return response;
    }
    return errorResponse(request, 422, "invalid_request", "Unknown action.");
  } catch (error) {
    if (error instanceof RateLimitExceededError) return rateLimitResponse(request, error.retryAfterSeconds);
    const message = error instanceof Error ? error.message : "";
    if (message === "unauthorized") {
      return errorResponse(request, 401, "unauthorized", "Authentication required.");
    }
    if (message === "invalid_json") return errorResponse(request, 400, "invalid_json", "Invalid JSON.");
    const code = typeof error === "object" && error !== null && "code" in error ? String(error.code) : "";
    if (code === "42501") return errorResponse(request, 403, "forbidden", "Account is closed.");
    // Never log the content, the key or the database row.
    console.error("notebook-backup failed", code || (error instanceof Error ? error.name : "unknown"));
    return errorResponse(request, 500, "backup_failed", "Unable to process the notebook copy.");
  }
}

if (import.meta.main) Deno.serve(handler);
