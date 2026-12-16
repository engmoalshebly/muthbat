export interface MetaWhatsAppOtpInput {
  phoneNumberId: string;
  accessToken: string;
  templateName: string;
  templateLanguage?: string;
  includeCopyButton?: boolean;
  apiVersion?: string;
  phone: string;
  code: string;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
}

const DEFAULT_GRAPH_API_VERSION = "v21.0";
const DEFAULT_TEMPLATE_LANGUAGE = "ar";

/**
 * Send one OTP verification code through the official Meta WhatsApp Business
 * Cloud API using an approved Authentication template.
 */
export async function sendMetaWhatsAppOtp(
  input: MetaWhatsAppOtpInput,
): Promise<Response> {
  const phoneNumberId = input.phoneNumberId.trim();
  if (!/^\d{5,30}$/.test(phoneNumberId)) {
    throw new Error("invalid_meta_phone_number_id");
  }
  const accessToken = input.accessToken.trim();
  if (!accessToken) {
    throw new Error("meta_access_token_required");
  }
  const templateName = input.templateName.trim();
  if (!/^[a-z0-9_]{1,512}$/.test(templateName)) {
    throw new Error("invalid_meta_template_name");
  }
  const apiVersion = (input.apiVersion?.trim() || DEFAULT_GRAPH_API_VERSION);
  if (!/^v\d+\.\d+$/.test(apiVersion)) {
    throw new Error("invalid_meta_api_version");
  }
  const templateLanguage = (
    input.templateLanguage?.trim() || DEFAULT_TEMPLATE_LANGUAGE
  );
  if (!/^[a-z]{2}(_[A-Z]{2})?$/.test(templateLanguage)) {
    throw new Error("invalid_meta_template_language");
  }
  const phoneDigits = input.phone.replace(/\D/g, "");
  if (!/^\d{8,15}$/.test(phoneDigits)) {
    throw new Error("invalid_meta_recipient");
  }
  const otpCode = input.code.trim();
  if (!/^\d{4,10}$/.test(otpCode)) {
    throw new Error("invalid_otp_code");
  }

  const components: Record<string, unknown>[] = [
    {
      type: "body",
      parameters: [
        { type: "text", text: otpCode },
      ],
    },
  ];
  if (input.includeCopyButton !== false) {
    components.push({
      type: "button",
      sub_type: "url",
      index: "0",
      parameters: [
        { type: "text", text: otpCode },
      ],
    });
  }

  const endpoint =
    `https://graph.facebook.com/${apiVersion}/${phoneNumberId}/messages`;

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), input.timeoutMs ?? 10_000);
  try {
    return await (input.fetchImpl ?? fetch)(endpoint, {
      method: "POST",
      redirect: "error",
      headers: {
        "Authorization": `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        messaging_product: "whatsapp",
        recipient_type: "individual",
        to: phoneDigits,
        type: "template",
        template: {
          name: templateName,
          language: { code: templateLanguage },
          components,
        },
      }),
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Extract a bounded, non-PII error category from a Meta Graph API error
 * response so logs help operators diagnose issues without leaking secrets.
 */
export async function classifyMetaWhatsAppError(
  response: Response,
): Promise<string> {
  try {
    const payload = await response.json();
    const code = Number(payload?.error?.code);
    if (code === 190) return "invalid_access_token";
    if (code === 131030) return "recipient_not_allowed";
    if (code === 131026) return "recipient_undeliverable";
    if (code === 131042 || code === 131048 || code === 130429) {
      return "billing_or_rate_limit";
    }
    if (code === 132000 || code === 132001 || code === 132012) {
      return "template_mismatch";
    }
    if (Number.isInteger(code) && code > 0) {
      return `meta_error_${code}`;
    }
  } catch {
    // Non-JSON or empty response body.
  }
  return response.status === 401 || response.status === 403
    ? "auth_rejected"
    : "unknown";
}
