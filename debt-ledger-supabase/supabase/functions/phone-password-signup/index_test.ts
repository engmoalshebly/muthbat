// The guard returns before any network or database call, so nothing is mocked.
Deno.test("unverified password signup is refused outside dev/staging, whatever the flag says", async () => {
  const originalServe = Deno.serve;
  const saved = new Map<string, string | undefined>();
  const setEnv = (key: string, value: string | undefined) => {
    if (!saved.has(key)) saved.set(key, Deno.env.get(key));
    if (value === undefined) Deno.env.delete(key); else Deno.env.set(key, value);
  };
  let handler: (request: Request) => Promise<Response>;
  try {
    Deno.serve = ((callback: typeof handler) => { handler = callback; return {}; }) as unknown as typeof Deno.serve;
    await import("./index.ts");
    const status = async (appEnv: string | undefined, flag: string | undefined) => {
      setEnv("APP_ENV", appEnv);
      setEnv("ALLOW_PHONE_PASSWORD_SIGNUP", flag);
      const response = await handler!(new Request("https://example.test/phone-password-signup", {
        method: "POST", headers: { "content-type": "application/json" },
        // Invalid on purpose: an open gate answers 422 without touching Auth.
        body: JSON.stringify({ phone: "+967777123456", password: "short", displayName: "Probe" }),
      }));
      await response.body?.cancel();
      return response.status;
    };
    for (const [appEnv, flag] of [["prod", "true"], [undefined, "true"], ["production", "true"], ["staging", "false"], ["staging", undefined]] as const) {
      const code = await status(appEnv, flag);
      if (code !== 403) throw new Error(`APP_ENV=${appEnv} flag=${flag} must be refused, got ${code}`);
    }
    const open = await status("staging", "true");
    if (open !== 422) throw new Error(`staging with the flag must reach validation, got ${open}`);
  } finally {
    Deno.serve = originalServe;
    for (const [key, value] of saved) { if (value === undefined) Deno.env.delete(key); else Deno.env.set(key, value); }
  }
});
