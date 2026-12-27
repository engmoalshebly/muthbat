// All HTTP calls are intercepted: no account is created, closed or deleted.
Deno.test("account deletion needs a session, an explicit confirmation and the password", async () => {
  const originalFetch = globalThis.fetch;
  const originalServe = Deno.serve;
  const env = new Map<string, string | undefined>();
  for (const [key, value] of Object.entries({ SUPABASE_URL: "https://example.test", SUPABASE_ANON_KEY: "test-anon-key", SUPABASE_SERVICE_ROLE_KEY: "test-service-key", DARAI_CHANNEL_SECRET: "test-channel-secret" })) {
    env.set(key, Deno.env.get(key));
    Deno.env.set(key, value);
  }
  const userId = "d1950000-0000-4000-8000-000000000001";
  const calls: string[] = [];
  let passwordAccepted = false;
  let blockers = { open_balances: 0, open_disputes: 0 };
  const darai: string[] = [];
  let daraiStatus = 200;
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
      if (url.host === "darai-widget.prideidea.com") {
        darai.push([method, url.pathname.split(userId)[1], typeof init?.body === "string" && init.body].filter(Boolean).join(" "));
        return method === "DELETE"
          ? Promise.resolve(new Response(null, { status: 204 }))
          : reply({ data: { has_avatar: true } }, daraiStatus);
      }
      if (url.pathname === "/auth/v1/user") {
        return authorization === "Bearer valid-user-token"
          ? reply({ id: userId, phone: "967777123456", aud: "authenticated" })
          : reply({ msg: "invalid" }, 401);
      }
      if (url.pathname.endsWith("/service_consume_rate_limit")) return reply(null);
      if (url.pathname === "/auth/v1/token") {
        calls.push("password");
        return passwordAccepted
          ? reply({ access_token: "a", refresh_token: "r", token_type: "bearer", expires_in: 900, user: { id: userId, aud: "authenticated" } })
          : reply({ error_code: "invalid_credentials", msg: "Invalid login credentials" }, 400);
      }
      if (url.pathname.endsWith("/service_account_deletion_blockers")) { calls.push("blockers"); return reply(blockers); }
      if (url.pathname === "/rest/v1/businesses") { calls.push("stores"); return reply([{ id: "store-1" }]); }
      if (url.pathname.startsWith("/storage/v1/object/list/")) {
        return reply([{ name: url.pathname.endsWith("/avatars") ? "avatar-1.jpg" : "logo-1.png" }]);
      }
      if (url.pathname.startsWith("/storage/v1/object/") && method === "DELETE") {
        calls.push(`remove:${url.pathname.split("/").pop()}:${init?.body as string}`);
        return reply([]);
      }
      if (url.pathname.endsWith("/service_close_user_account")) { calls.push("close"); return reply({ status: "closed" }); }
      if (url.pathname === `/auth/v1/admin/users/${userId}` && method === "DELETE") {
        calls.push(`delete:${JSON.stringify(init?.body ? JSON.parse(init.body as string) : null)}`);
        return reply({});
      }
      throw new Error(`Unexpected request ${method} ${url}`);
    }) as typeof fetch;
    await import("./index.ts");
    const send = async (token: string, body: unknown) => {
      const response = await handler!(new Request("https://example.test/delete-account", {
        method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      }));
      await response.body?.cancel();
      return response.status;
    };
    const ok = { confirm: "DELETE_MY_ACCOUNT", password: "correct-password" };
    if (await send("stolen-or-anon-token", ok) !== 401) throw new Error("A request without a valid session must be refused");
    if (await send("valid-user-token", { password: "correct-password" }) !== 422) throw new Error("Missing confirmation must be refused");
    if (await send("valid-user-token", ok) !== 403) throw new Error("A wrong password must be refused");
    if (calls.some((call) => call !== "password")) throw new Error("Nothing may be closed or deleted before the password is proven");
    passwordAccepted = true;
    blockers = { open_balances: 2, open_disputes: 1 };
    if (await send("valid-user-token", ok) !== 409) throw new Error("A store with open customer balances must not be closed");
    if (calls.includes("close")) throw new Error("Nothing may be closed while customers still have balances or disputes");
    blockers = { open_balances: 0, open_disputes: 0 };
    if (await send("valid-user-token", ok) !== 200) throw new Error("A confirmed request must succeed");
    const removed = calls.filter((call) => call.startsWith("remove:"));
    if (!removed.some((c) => c.includes("avatars") && c.includes(`${userId}/avatar-1.jpg`)) ||
        !removed.some((c) => c.includes("business-assets") && c.includes("store-1/logo/logo-1.png"))) {
      throw new Error(`The avatar and store logo must be removed, got ${removed.join(" | ")}`);
    }
    const tail = calls.filter((call) => !call.startsWith("remove:")).slice(-5);
    if (tail[0] !== "password" || tail[1] !== "blockers" || tail[2] !== "stores" || tail[3] !== "close" ||
        tail[4] !== 'delete:{"should_soft_delete":true}') {
      throw new Error(`Deletion must close data then soft-delete the auth user, got ${tail.join(" > ")}`);
    }
    // The assistant's service loses the name, phone and photo as well.
    const cleared = ["GET", 'PUT {"name":"حساب محذوف","custom_fields":{"phone":""}}', "PUT /avatar", "DELETE /avatar"];
    if (JSON.stringify(darai) !== JSON.stringify(cleared)) throw new Error(`The assistant profile must be cleared, got ${darai.join(" > ")}`);
    // Nothing to clear for someone it never knew, and its failure keeps no account open.
    for (const status of [404, 503]) {
      darai.length = 0;
      daraiStatus = status;
      if (await send("valid-user-token", ok) !== 200) throw new Error(`Deletion must succeed when Darai answers ${status}`);
      if (darai.length !== 1) throw new Error(`Nothing more may be sent after ${status}, got ${darai.join(" > ")}`);
    }
  } finally {
    Deno.serve = originalServe;
    globalThis.fetch = originalFetch;
    for (const [key, value] of env) { if (value === undefined) Deno.env.delete(key); else Deno.env.set(key, value); }
  }
});
