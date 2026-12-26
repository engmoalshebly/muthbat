Deno.test("disabled or unconfigured OTP never creates a challenge or sends a message", async () => {
  const originalServe = Deno.serve;
  const originalFetch = globalThis.fetch;
  const previous = new Map<string, string | undefined>();
  for (
    const [name, value] of Object.entries({
      WHATSAPP_OTP_ENABLED: "false",
      OPENWA_BASE_URL: "https://notify.example.test",
      OPENWA_SESSION_ID: "session",
      OPENWA_API_KEY: "",
    })
  ) {
    previous.set(name, Deno.env.get(name));
    Deno.env.set(name, value);
  }
  let handler: (request: Request) => Promise<Response>;
  let requests = 0;
  try {
    Deno.serve = ((callback: typeof handler) => {
      handler = callback;
      return {};
    }) as unknown as typeof Deno.serve;
    globalThis.fetch = (() => {
      requests++;
      throw new Error("Unexpected network call before delivery is configured");
    }) as typeof fetch;
    await import("./index.ts");
    const request = () =>
      new Request("https://example.test/send-whatsapp-otp", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ phone: "+967777123456" }),
      });
    const disabled = await handler!(request());
    if (disabled.status !== 503 || requests !== 0) {
      throw new Error("Disabled OTP performed work");
    }
    Deno.env.set("WHATSAPP_OTP_ENABLED", "true");
    const unconfigured = await handler!(request());
    if (unconfigured.status !== 503 || requests !== 0) {
      throw new Error("Missing gateway key consumed a challenge or rate limit");
    }
  } finally {
    Deno.serve = originalServe;
    globalThis.fetch = originalFetch;
    for (const [name, value] of previous) {
      if (value === undefined) Deno.env.delete(name);
      else Deno.env.set(name, value);
    }
  }
});

Deno.test("codes for everyone together stop at a total limit", async () => {
  const originalServe = Deno.serve;
  const originalFetch = globalThis.fetch;
  const originalError = console.error;
  const settings = {
    WHATSAPP_OTP_ENABLED: "true",
    OTP_PROVIDER: "openwa",
    OPENWA_BASE_URL: "https://notify.example.test",
    OPENWA_SESSION_ID: "session",
    OPENWA_API_KEY: "test-key",
    SUPABASE_URL: "https://project.example.test",
    SUPABASE_SERVICE_ROLE_KEY: "test-service-key",
    OTP_MAX_PER_HOUR: "2",
    OTP_MAX_PER_DAY: "not a number",
  };
  const previous = new Map(
    Object.keys(settings).map((name) => [name, Deno.env.get(name)]),
  );
  const hits = new Map<string, number>();
  const limits = new Map<string, number>();
  const logged: string[] = [];
  let challenges = 0;
  let messages = 0;
  let handler: ((request: Request) => Promise<Response>) | undefined;
  try {
    for (const [name, value] of Object.entries(settings)) {
      Deno.env.set(name, value);
    }
    console.error = (...parts: unknown[]) => {
      logged.push(parts.join(" "));
    };
    Deno.serve = ((callback: typeof handler) => {
      handler = callback;
      return {};
    }) as unknown as typeof Deno.serve;
    const answer = (body: unknown, status = 200) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "content-type": "application/json" },
      });
    globalThis.fetch = (async (input: Request | URL | string, init?: RequestInit) => {
      const request = new Request(input, init);
      if (request.url.startsWith("https://notify.example.test")) {
        messages++;
        return answer({ id: "message" }, 201);
      }
      const body = await request.json();
      if (request.url.endsWith("/service_consume_rate_limit")) {
        // Counts as private.service_consume_rate_limit does.
        const key = `${body.p_scope}|${body.p_subject_key}`;
        const count = (hits.get(key) ?? 0) + 1;
        limits.set(body.p_scope, body.p_max_hits);
        if (count > body.p_max_hits) {
          return answer({ code: "42901", message: "Rate limit exceeded" }, 400);
        }
        hits.set(key, count);
        return answer(null);
      }
      if (request.url.endsWith("/service_request_whatsapp_otp")) {
        challenges++;
        return answer({ challenge_id: `challenge-${challenges}`, code: "123456" });
      }
      throw new Error(`Unexpected call: ${request.url}`);
    }) as typeof fetch;

    // A copy of its own: the first test already loaded the function.
    await import("./index.ts?total-limit");
    const send = (caller: number) =>
      handler!(
        new Request("https://example.test/send-whatsapp-otp", {
          method: "POST",
          headers: {
            "content-type": "application/json",
            "cf-connecting-ip": `203.0.113.${caller}`,
          },
          body: JSON.stringify({ phone: `+96777712345${caller}` }),
        }),
      );

    // Every request comes from another phone and another address.
    const statuses = [];
    for (const caller of [1, 2]) statuses.push((await send(caller)).status);
    if (statuses.join() !== "201,201") throw new Error(`Got ${statuses}`);

    const refused = await send(3);
    const error = (await refused.json()).error;
    if (refused.status !== 503 || error.code !== "otp_delivery_unavailable") {
      throw new Error(`Got ${refused.status} ${error.code}`);
    }
    if (challenges !== 2 || messages !== 2) {
      throw new Error(`${challenges} codes and ${messages} messages`);
    }
    if (!logged.some((line) => line.includes("total limit"))) {
      throw new Error("Nobody would know that sending has stopped");
    }
    // An unreadable setting falls back to the default, never to no limit.
    if (limits.get("auth-otp-request-total-day") !== 500) {
      throw new Error(`Day limit ${limits.get("auth-otp-request-total-day")}`);
    }
  } finally {
    Deno.serve = originalServe;
    globalThis.fetch = originalFetch;
    console.error = originalError;
    for (const [name, value] of previous) {
      if (value === undefined) Deno.env.delete(name);
      else Deno.env.set(name, value);
    }
  }
});
