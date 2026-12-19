import { errorResponse, rateLimitResponse } from "./http.ts";

type ProofError = { status?: number; code?: string; message?: string } | null;

/**
 * The answer when proving the account password failed. Only a credential
 * refusal is a wrong password: a rate limit (every proof comes from this
 * server's address, so all users share Auth's bucket) or an outage must not
 * tell the person their correct password is wrong.
 */
export function passwordProofFailure(
  request: Request,
  error: ProofError,
  wrongPasswordMessage: string,
): Response {
  const code = error?.code ?? "";
  const message = (error?.message ?? "").toLowerCase();
  if (
    error?.status === 429 || code === "over_request_rate_limit" ||
    message.includes("rate limit") || message.includes("too many")
  ) {
    return rateLimitResponse(request, 60);
  }
  if (
    !error || code === "invalid_credentials" || error.status === 400 ||
    message.includes("invalid login credentials")
  ) {
    return errorResponse(request, 403, "wrong_password", wrongPasswordMessage);
  }
  console.error("password_proof_unavailable", error.status ?? "no_status", code || "no_code");
  return errorResponse(
    request,
    503,
    "password_check_unavailable",
    "The password could not be checked right now. Try again shortly.",
  );
}
