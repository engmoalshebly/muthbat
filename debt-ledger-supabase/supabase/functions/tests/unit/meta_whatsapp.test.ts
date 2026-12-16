import {
  classifyMetaWhatsAppError,
  sendMetaWhatsAppOtp,
} from "../../_shared/meta-whatsapp.ts";
import {
  deliverOtpWithFailover,
  resolveOtpProviders,
} from "../../_shared/otp-provider.ts";

function envFrom(map: Record<string, string>) {
  return (key: string) => map[key];
}

Deno.test("Meta WhatsApp OTP sends Graph API authentication template with copy button", async () => {
  let capturedUrl = "";
  let capturedInit: RequestInit | undefined;

  const response = await sendMetaWhatsAppOtp({
    phoneNumberId: "123456789012345",
    accessToken: "meta-test-token",
    templateName: "muthbat_otp_ar",
    templateLanguage: "ar",
    phone: "+967 775 451 608",
    code: "482910",
    fetchImpl: async (input, init) => {
      capturedUrl = String(input);
      capturedInit = init;
      return new Response(
        JSON.stringify({ messages: [{ id: "wamid.test" }] }),
        { status: 200 },
      );
    },
  });

  if (response.status !== 200) {
    throw new Error(`Expected HTTP 200, got ${response.status}`);
  }
  if (
    capturedUrl !== "https://graph.facebook.com/v21.0/123456789012345/messages"
  ) {
    throw new Error(`Unexpected Meta endpoint: ${capturedUrl}`);
  }
  if (capturedInit?.redirect !== "error") {
    throw new Error("Redirects must be rejected so tokens are never forwarded");
  }
  const headers = new Headers(capturedInit?.headers);
  if (headers.get("Authorization") !== "Bearer meta-test-token") {
    throw new Error("Missing Bearer token header");
  }
  const body = JSON.parse(String(capturedInit?.body));
  if (
    body.messaging_product !== "whatsapp" ||
    body.to !== "967775451608" ||
    body.type !== "template" ||
    body.template.name !== "muthbat_otp_ar" ||
    body.template.language.code !== "ar" ||
    body.template.components.length !== 2 ||
    body.template.components[0].parameters[0].text !== "482910" ||
    body.template.components[1].sub_type !== "url" ||
    body.template.components[1].parameters[0].text !== "482910"
  ) {
    throw new Error(`Malformed Meta template body: ${JSON.stringify(body)}`);
  }
});

Deno.test("Meta WhatsApp OTP omits button component when includeCopyButton is false", async () => {
  let capturedBody = "";
  await sendMetaWhatsAppOtp({
    phoneNumberId: "123456789012345",
    accessToken: "meta-test-token",
    templateName: "muthbat_otp_plain",
    includeCopyButton: false,
    phone: "+967775451608",
    code: "123456",
    fetchImpl: async (_input, init) => {
      capturedBody = String(init?.body ?? "");
      return new Response("{}", { status: 200 });
    },
  });
  const body = JSON.parse(capturedBody);
  if (body.template.components.length !== 1) {
    throw new Error("Expected only the body component when copy button is off");
  }
});

Deno.test("Meta WhatsApp classifies common Graph API errors without leaking payloads", async () => {
  const tokenErr = await classifyMetaWhatsAppError(
    new Response(JSON.stringify({ error: { code: 190, message: "secret" } }), {
      status: 401,
    }),
  );
  if (tokenErr !== "invalid_access_token") {
    throw new Error(`Unexpected category: ${tokenErr}`);
  }
  const allowErr = await classifyMetaWhatsAppError(
    new Response(JSON.stringify({ error: { code: 131030 } }), { status: 400 }),
  );
  if (allowErr !== "recipient_not_allowed") {
    throw new Error(`Unexpected category: ${allowErr}`);
  }
  const tplErr = await classifyMetaWhatsAppError(
    new Response(JSON.stringify({ error: { code: 132000 } }), { status: 400 }),
  );
  if (tplErr !== "template_mismatch") {
    throw new Error(`Unexpected category: ${tplErr}`);
  }
});

Deno.test("resolveOtpProviders prefers Meta first with OpenWA fallback in auto mode", () => {
  const providers = resolveOtpProviders(envFrom({
    OTP_PROVIDER: "auto",
    META_WA_PHONE_NUMBER_ID: "1234567890",
    META_WA_ACCESS_TOKEN: "token",
    META_WA_OTP_TEMPLATE_NAME: "otp_ar",
    OPENWA_BASE_URL: "https://notify.example.com",
    OPENWA_SESSION_ID: "prod",
    OPENWA_API_KEY: "key",
  }));
  if (
    providers.length !== 2 || providers[0].kind !== "meta" ||
    providers[1].kind !== "openwa"
  ) {
    throw new Error("Expected Meta primary and OpenWA secondary");
  }

  const metaOnly = resolveOtpProviders(envFrom({
    OTP_PROVIDER: "meta",
    OPENWA_BASE_URL: "https://notify.example.com",
    OPENWA_SESSION_ID: "prod",
    OPENWA_API_KEY: "key",
  }));
  if (metaOnly.length !== 0) {
    throw new Error("meta mode must fail closed when Meta secrets are missing");
  }
});

Deno.test("deliverOtpWithFailover automatically falls back to OpenWA if Meta fails", async () => {
  const calls: string[] = [];
  const providers = resolveOtpProviders(envFrom({
    META_WA_PHONE_NUMBER_ID: "1234567890",
    META_WA_ACCESS_TOKEN: "token",
    META_WA_OTP_TEMPLATE_NAME: "otp_ar",
    OPENWA_BASE_URL: "https://notify.example.com",
    OPENWA_SESSION_ID: "prod",
    OPENWA_API_KEY: "key",
  }));

  const result = await deliverOtpWithFailover({
    providers,
    phone: "+967775451608",
    code: "654321",
    appName: "مُثبَت",
    fetchImpl: async (input) => {
      const url = String(input);
      calls.push(url);
      if (url.startsWith("https://graph.facebook.com/")) {
        return new Response(
          JSON.stringify({ error: { code: 131042 } }),
          { status: 400 },
        );
      }
      return new Response("{}", { status: 201 });
    },
  });

  if (
    !result.delivered || result.provider !== "openwa" || calls.length !== 2 ||
    result.failures.length !== 1 ||
    result.failures[0].category !== "billing_or_rate_limit"
  ) {
    throw new Error(`Unexpected failover result: ${JSON.stringify(result)}`);
  }
});
