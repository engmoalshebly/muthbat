// All HTTP calls are intercepted: nothing reaches Darai.
type Call = { method: string; path: string; authorization: string; body: unknown };

const userId = "a5510000-0000-4000-8000-000000000001";
const secret = "test-channel-secret";
const customer = `/ws/embed/v1/appchat/channels/appchat_c1ef3e1c6887/customers/${userId}`;

function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

async function claims(token: string): Promise<{ sub?: string; exp?: number }> {
  const decode = (part: string) => Uint8Array.from(atob(part.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  const [header, payload, signature] = token.split(".");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  check(await crypto.subtle.verify("HMAC", key, decode(signature), new TextEncoder().encode(`${header}.${payload}`)), "The token must be signed with the channel secret");
  check(JSON.parse(new TextDecoder().decode(decode(header))).alg === "HS256", "Darai accepts HS256 only");
  return JSON.parse(new TextDecoder().decode(decode(payload)));
}

Deno.test("the assistant's identity is signed here and the profile goes only when asked", async () => {
  const originalFetch = globalThis.fetch;
  const originalServe = Deno.serve;
  const originalError = console.error;
  const env = new Map<string, string | undefined>();
  for (const [key, value] of Object.entries({
    SUPABASE_URL: "https://example.test", SUPABASE_ANON_KEY: "test-anon-key", SUPABASE_SERVICE_ROLE_KEY: "test-service-key",
    DARAI_CHANNEL_SECRET: secret,
  })) {
    env.set(key, Deno.env.get(key));
    Deno.env.set(key, value);
  }
  const darai: Call[] = [];
  const calls = () => darai.length;
  const logged: string[] = [];
  let profile: Record<string, unknown> = {};
  let stores: unknown[] = [];
  let photoBytes = 10;
  let photoError: { status: number; body: unknown } | null = null;
  let hadPhoto = false;
  let daraiStatus = 200;
  let limited = false;
  let handler: (request: Request) => Promise<Response>;
  try {
    console.error = (...parts: unknown[]) => { logged.push(parts.join(" ")); };
    Deno.serve = ((callback: typeof handler) => { handler = callback; return {}; }) as unknown as typeof Deno.serve;
    globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
      const request = input instanceof Request ? input : null;
      const url = new URL(request ? request.url : input.toString());
      const method = request?.method ?? init?.method ?? "GET";
      const authorization = new Headers(request?.headers ?? init?.headers).get("authorization") ?? "";
      const reply = (data: unknown, status = 200) =>
        new Response(status === 204 ? null : JSON.stringify(data), { status, headers: { "content-type": "application/json" } });
      if (url.host === "darai-widget.prideidea.com") {
        const raw = init?.body;
        const body = typeof raw === "string" ? JSON.parse(raw) : raw ? (await new Response(raw).arrayBuffer()).byteLength : null;
        darai.push({ method, path: url.pathname, authorization, body });
        if (daraiStatus !== 200) return reply({ detail: "refused" }, daraiStatus);
        if (method === "DELETE") return reply(null, 204);
        return reply({ data: { has_avatar: hadPhoto }, inbox: { applied: true } });
      }
      if (url.pathname === "/auth/v1/user") {
        return authorization === "Bearer valid-user-token"
          ? reply({ id: userId, phone: "967777123456", aud: "authenticated" })
          : reply({ msg: "invalid" }, 401);
      }
      if (url.pathname.endsWith("/service_consume_rate_limit")) {
        return limited ? reply({ code: "42901", message: "Rate limit exceeded" }, 400) : reply(null);
      }
      if (url.pathname === "/rest/v1/profiles") return reply(profile);
      if (url.pathname === "/rest/v1/businesses") return reply(stores);
      if (url.pathname.startsWith("/storage/v1/object/")) {
        check(authorization === "Bearer valid-user-token", "The photo must be read with the person's own access");
        if (photoError) return reply(photoError.body, photoError.status);
        return new Response(new Uint8Array(photoBytes), { status: 200, headers: { "content-type": "image/jpeg" } });
      }
      throw new Error(`Unexpected request ${method} ${url}`);
    }) as typeof fetch;
    await import("./index.ts");
    const send = async (body: unknown, token = "valid-user-token") => {
      darai.length = 0;
      const response = await handler!(new Request("https://example.test/assistant-identity", {
        method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      }));
      return { status: response.status, body: await response.json(), cache: response.headers.get("cache-control") };
    };

    check((await send({}, "stolen-or-anon-token")).status === 401, "A request without a valid session must be refused");

    // Connecting: the account number only.
    const signed = await send({});
    check(signed.status === 200 && signed.cache === "no-store", `The token must be given and never cached, got ${signed.status}`);
    const token = await claims(signed.body.token);
    const life = token.exp! - Math.floor(Date.now() / 1000);
    check(token.sub === userId, "The token must name the caller");
    check(life > 600 && life < 900, `Darai refuses tokens that live 15 minutes or more, got ${life}`);
    check(Math.abs(signed.body.expires_in - life) <= 2, "The app must know when the token ends");
    check(!signed.body.token.includes(secret) && calls() === 0, "Connecting must send no personal data");

    // A merchant's first question: name, own phone and photo.
    profile = { display_name: " سارة أحمد ", customer_display_name: "أم علي", avatar_path: `${userId}/me.jpg`, user_type: "merchant" };
    check((await send({ share_profile: true })).status === 200, "A merchant's profile must be accepted");
    check(darai.map((c) => `${c.method} ${c.path}`).join() === `PUT ${customer},PUT ${customer}/avatar`, `The photo must follow the profile, got ${darai.map((c) => c.method + c.path)}`);
    check(JSON.stringify(darai[0].body) === JSON.stringify({ name: "سارة أحمد", phone: "+967777123456" }), `Only the name and phone may be sent, got ${JSON.stringify(darai[0].body)}`);
    check(darai[1].body === 10 && darai.every((c) => c.authorization === `Bearer ${secret}`), "The photo and the channel secret must be sent");

    // A customer: the name only, even with a photo.
    profile = { ...profile, user_type: "customer" };
    await send({ share_profile: true });
    check(calls() === 1 && JSON.stringify(darai[0].body) === JSON.stringify({ name: "أم علي" }), `A customer sends the name only, got ${JSON.stringify(darai)}`);

    // Someone who signed up as a customer and opened a store is a merchant.
    stores = [{ id: "store-1" }];
    await send({ share_profile: true });
    check((darai[0].body as { phone?: string }).phone === "+967777123456", "A store owner is a merchant");
    stores = [];

    // Stand-in names are not names, and there is then nothing to send.
    profile = { display_name: "مستخدم", customer_display_name: null, avatar_path: null, user_type: "customer" };
    check((await send({ share_profile: true })).status === 200 && calls() === 0, "A stand-in name must not be sent");

    // A removed photo is replaced in the inbox, which keeps the old one otherwise.
    profile = { display_name: "سارة أحمد", customer_display_name: null, avatar_path: null, user_type: "merchant" };
    hadPhoto = true;
    await send({ share_profile: true });
    check(darai.map((c) => c.method).join() === "PUT,PUT,DELETE", `A removed photo must be erased, got ${darai.map((c) => c.method)}`);
    hadPhoto = false;

    // A photo that cannot be read for now is not a removed one: Darai keeps it
    // and the app is told to try again. One that is gone from storage is.
    profile = { ...profile, avatar_path: `${userId}/me.jpg` };
    hadPhoto = true;
    photoError = { status: 503, body: { statusCode: "503", error: "unavailable", message: "unavailable" } };
    check((await send({ share_profile: true })).status === 502 && calls() === 0, "A photo that could not be read must not be erased");
    photoError = { status: 400, body: { statusCode: "404", error: "not_found", message: "Object not found" } };
    check((await send({ share_profile: true })).status === 200, "A photo that is gone must not stop the profile");
    check(darai.map((c) => c.method).join() === "PUT,PUT,DELETE", `A photo that is gone must be erased, got ${darai.map((c) => c.method)}`);
    photoError = null;
    hadPhoto = false;

    // Darai takes photos up to 2 MB; the rest still goes.
    photoBytes = 2 * 1024 * 1024 + 1;
    check((await send({ share_profile: true })).status === 200 && calls() === 1, "A photo that is too large must be left out");
    // Someone else's file is never read.
    photoBytes = 10;
    profile = { ...profile, avatar_path: "a5510000-0000-4000-8000-000000000002/me.jpg" };
    await send({ share_profile: true });
    check(calls() === 1, "Only the person's own photo may be sent");

    logged.length = 0;
    daraiStatus = 401;
    check((await send({ share_profile: true })).status === 502, "A refusal from Darai must be reported");
    check(logged.length === 1 && logged[0].includes("401"), "The refusal must be logged");
    check(!/سارة|967777|test-channel-secret/.test(logged.join()), "Logs must hold no personal data or secret");
    daraiStatus = 200;

    limited = true;
    check((await send({})).status === 429, "Too many requests must be refused");
    limited = false;

    Deno.env.set("DARAI_CHANNEL_SECRET", "");
    const unset = await send({});
    check(unset.status === 503 && unset.body.error.code === "assistant_identity_unavailable", "Without the secret there is no identity");
  } finally {
    Deno.serve = originalServe;
    globalThis.fetch = originalFetch;
    console.error = originalError;
    for (const [key, value] of env) { if (value === undefined) Deno.env.delete(key); else Deno.env.set(key, value); }
  }
});
