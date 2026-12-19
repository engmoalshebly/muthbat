import { corsHeaders } from "./cors.ts";

export function json(request: Request, body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(request), "Content-Type": "application/json; charset=utf-8" },
  });
}

export function errorResponse(
  request: Request,
  status: number,
  code: string,
  message: string,
  extraHeaders: HeadersInit = {},
): Response {
  const response = json(request, { error: { code, message } }, status);
  const headers = new Headers(response.headers);
  for (const [key, value] of Object.entries(extraHeaders)) headers.set(key, String(value));
  return new Response(response.body, { status, headers });
}

/**
 * The body carries the wait as well as the header: the app's functions client
 * does not expose response headers, and without it the app could only guess.
 */
export function rateLimitResponse(request: Request, retryAfterSeconds: number): Response {
  const seconds = Math.max(1, Math.ceil(retryAfterSeconds));
  const response = json(request, {
    error: { code: "rate_limited", message: "Too many requests. Please try again later.", retryAfterSeconds: seconds },
  }, 429);
  const headers = new Headers(response.headers);
  headers.set("Retry-After", String(seconds));
  return new Response(response.body, { status: 429, headers });
}

export async function readJson<T>(request: Request): Promise<T> {
  try {
    return await request.json() as T;
  } catch {
    throw new Error("invalid_json");
  }
}

export function requirePost(request: Request): Response | null {
  return request.method === "POST" ? null : errorResponse(request, 405, "method_not_allowed", "POST is required");
}
