// All HTTP calls are intercepted: no password is changed and no session is revoked.
Deno.test("password change needs a session, the current password and a valid new password", async () => {
  const originalFetch = globalThis.fetch;
  const originalServe = Deno.serve;
  const env = new Map<string, string | undefined>();
  for (const [key, value] of Object.entries({ SUPABASE_URL: "https://example.test", SUPABASE_ANON_KEY: "test-anon-key", SUPABASE_SERVICE_ROLE_KEY: "test-service-key" })) {
    env.set(key, Deno.env.get(key));
    Deno.env.set(key, value);
  }
  const userId = "c4a10000-0000-4000-8000-000000000001";
  const calls: string[] = [];
  let passwordAccepted = false;
  let handler: (request: Request) => Promise<Response>;
  try {
    Deno.serve = ((callback: typeof handler) => { handler = callback; return {}; }) as unknown as typeof Deno.serve;
    globalThis.fetch = ((input: string | URL | Request, init?: RequestInit) => {
      const request = input instanceof Request ? input : null;
      const url = new URL(request ? request.url : input.toString());
      const method = request?.method ?? init?.method ?? "GET";
      const authorization = new Headers(request?.headers ?? init?.headers).get("authorization") ?? "";
      const reply = (data: unknown, status = 200) =>
        Promise.resolve(new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json" } }));
      if (url.pathname === "/auth/v1/user") {
        return authorization === "Bearer valid-user-token"
          ? reply({ id: userId, phone: "967777123456", aud: "authenticated" })
          : reply({ msg: "invalid" }, 401);
      }
      if (url.pathname.endsWith("/service_consume_rate_limit")) return reply(null);
      if (url.pathname === "/auth/v1/token") {
        calls.push("verify");
        return passwordAccepted
          ? reply({ access_token: "proof-token", refresh_token: "r", token_type: "bearer", expires_in: 900, user: { id: userId, aud: "authenticated" } })
          : reply({ error_code: "invalid_credentials", msg: "Invalid login credentials" }, 400);
      }
      if (url.pathname === "/auth/v1/logout") {
        calls.push(`logout:${url.searchParams.get("scope")}`);
        return Promise.resolve(new Response(null, { status: 204 }));
      }
      if (url.pathname === `/auth/v1/admin/users/${userId}` && method === "PUT") {
        calls.push(`update:${JSON.stringify(init?.body ? JSON.parse(init.body as string) : null)}`);
        return reply({ id: userId });
      }
      throw new Error(`Unexpected request ${method} ${url}`);
    }) as typeof fetch;
    await import("./index.ts");
    const send = async (token: string, body: unknown) => {
      const response = await handler!(new Request("https://example.test/change-password", {
        method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      }));
      await response.body?.cancel();
      return response.status;
    };
    const ok = { current_password: "old-password", new_password: "new-password-1" };
    if (await send("stolen-or-anon-token", ok) !== 401) throw new Error("A request without a valid session must be refused");
    if (await send("valid-user-token", { new_password: "new-password-1" }) !== 422) throw new Error("A missing current password must be refused");
    if (await send("valid-user-token", { ...ok, new_password: "short" }) !== 422) throw new Error("A short new password must be refused");
    if (await send("valid-user-token", { ...ok, new_password: "old-password" }) !== 422) throw new Error("An unchanged password must be refused");
    if (await send("valid-user-token", ok) !== 403) throw new Error("A wrong current password must be refused");
    if (calls.some((call) => call !== "verify")) throw new Error("Nothing may change before the current password is proven");
    passwordAccepted = true;
    if (await send("valid-user-token", ok) !== 200) throw new Error("A proven request must succeed");
    const update = calls.find((call) => call.startsWith("update:"));
    if (update !== 'update:{"password":"new-password-1"}') throw new Error(`Unexpected update ${update}`);
    if (!calls.includes("logout:others")) throw new Error("Other sessions must be signed out after the change");
    const updatesBefore = calls.filter((call) => call.startsWith("update:")).length;
    if (await send("valid-user-token", { current_password: "old-password", verify_only: true }) !== 200) {
      throw new Error("Proving the password alone must succeed");
    }
    if (calls.filter((call) => call.startsWith("update:")).length !== updatesBefore) {
      throw new Error("A verify-only request must not change the password");
    }
    passwordAccepted = false;
    if (await send("valid-user-token", { current_password: "guess", verify_only: true }) !== 403) {
      throw new Error("A verify-only request with a wrong password must be refused");
    }
  } finally {
    Deno.serve = originalServe;
    globalThis.fetch = originalFetch;
    for (const [key, value] of env) { if (value === undefined) Deno.env.delete(key); else Deno.env.set(key, value); }
  }
});
