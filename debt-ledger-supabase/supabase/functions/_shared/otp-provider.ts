import {
  classifyMetaWhatsAppError,
  sendMetaWhatsAppOtp,
} from "./meta-whatsapp.ts";
import { sendOpenWaText } from "./openwa.ts";

export type OtpProviderMode = "auto" | "meta" | "openwa";

export interface MetaProviderConfig {
  kind: "meta";
  phoneNumberId: string;
  accessToken: string;
  templateName: string;
  templateLanguage: string;
  includeCopyButton: boolean;
  apiVersion: string;
}

export interface OpenWaProviderConfig {
  kind: "openwa";
  baseUrl: string;
  sessionId: string;
  apiKey: string;
}

export type OtpProviderConfig = MetaProviderConfig | OpenWaProviderConfig;

export interface OtpDeliveryAttemptFailure {
  provider: "meta" | "openwa";
  status: number | null;
  category: string;
  networkError: boolean;
}

export interface OtpDeliveryResult {
  delivered: boolean;
  provider?: "meta" | "openwa";
  failures: OtpDeliveryAttemptFailure[];
}

export type EnvReader = (key: string) => string | undefined;

function readTrimmed(getEnv: EnvReader, key: string): string {
  return getEnv(key)?.trim() ?? "";
}

/**
 * Resolve ordered OTP delivery providers from environment secrets.
 *
 * - `OTP_PROVIDER=meta`: Meta WhatsApp Cloud API only.
 * - `OTP_PROVIDER=openwa`: OpenWA only.
 * - `OTP_PROVIDER=auto` (default): Meta primary if configured, with OpenWA as
 *   automatic failover if also configured (or OpenWA alone when Meta is absent).
 */
export function resolveOtpProviders(
  getEnv: EnvReader = (k) => Deno.env.get(k),
): OtpProviderConfig[] {
  const rawMode = readTrimmed(getEnv, "OTP_PROVIDER").toLowerCase();
  const mode: OtpProviderMode = rawMode === "meta" || rawMode === "openwa"
    ? rawMode
    : "auto";

  const metaPhoneNumberId = readTrimmed(getEnv, "META_WA_PHONE_NUMBER_ID");
  const metaAccessToken = readTrimmed(getEnv, "META_WA_ACCESS_TOKEN");
  const metaTemplateName = readTrimmed(getEnv, "META_WA_OTP_TEMPLATE_NAME");
  const metaConfig: MetaProviderConfig | null =
    metaPhoneNumberId && metaAccessToken && metaTemplateName
      ? {
        kind: "meta",
        phoneNumberId: metaPhoneNumberId,
        accessToken: metaAccessToken,
        templateName: metaTemplateName,
        templateLanguage: readTrimmed(getEnv, "META_WA_OTP_TEMPLATE_LANG") ||
          "ar",
        includeCopyButton:
          readTrimmed(getEnv, "META_WA_OTP_COPY_BUTTON").toLowerCase() !==
            "false",
        apiVersion: readTrimmed(getEnv, "META_WA_API_VERSION") || "v21.0",
      }
      : null;

  const openWaBaseUrl = readTrimmed(getEnv, "OPENWA_BASE_URL");
  const openWaSessionId = readTrimmed(getEnv, "OPENWA_SESSION_ID");
  const openWaApiKey = readTrimmed(getEnv, "OPENWA_API_KEY");
  const openWaConfig: OpenWaProviderConfig | null =
    openWaBaseUrl && openWaSessionId && openWaApiKey
      ? {
        kind: "openwa",
        // Supabase local runs inside Docker, while OpenWA runs on the host.
        baseUrl: openWaBaseUrl.replace(
          /127\.0\.0\.1|localhost/,
          "host.docker.internal",
        ),
        sessionId: openWaSessionId,
        apiKey: openWaApiKey,
      }
      : null;

  if (mode === "meta") {
    return metaConfig ? [metaConfig] : [];
  }
  if (mode === "openwa") {
    return openWaConfig ? [openWaConfig] : [];
  }

  const ordered: OtpProviderConfig[] = [];
  if (metaConfig) ordered.push(metaConfig);
  if (openWaConfig) ordered.push(openWaConfig);
  return ordered;
}

async function classifyOpenWaError(response: Response): Promise<string> {
  try {
    const payload = await response.json();
    const message = Array.isArray(payload?.message)
      ? payload.message.join(" ")
      : typeof payload?.message === "string"
      ? payload.message
      : "";
    if (/session.*(not active|not started)|start the session/i.test(message)) {
      return "session_inactive";
    }
    if (/chatId|text|validation|must be/i.test(message)) {
      return "invalid_request";
    }
  } catch {
    // Non-JSON or empty response body.
  }
  return response.status === 400 ? "bad_request" : "unknown";
}

/**
 * Deliver an OTP across the resolved provider list in order, failing over
 * automatically to the next configured provider if the primary fails.
 */
export async function deliverOtpWithFailover(params: {
  providers: OtpProviderConfig[];
  phone: string;
  code: string;
  appName: string;
  fetchImpl?: typeof fetch;
}): Promise<OtpDeliveryResult> {
  const failures: OtpDeliveryAttemptFailure[] = [];

  for (const provider of params.providers) {
    try {
      const response = provider.kind === "meta"
        ? await sendMetaWhatsAppOtp({
          phoneNumberId: provider.phoneNumberId,
          accessToken: provider.accessToken,
          templateName: provider.templateName,
          templateLanguage: provider.templateLanguage,
          includeCopyButton: provider.includeCopyButton,
          apiVersion: provider.apiVersion,
          phone: params.phone,
          code: params.code,
          fetchImpl: params.fetchImpl,
        })
        : await sendOpenWaText({
          baseUrl: provider.baseUrl,
          sessionId: provider.sessionId,
          apiKey: provider.apiKey,
          phone: params.phone,
          text:
            `رمز التحقق في ${params.appName}: ${params.code}\nلا تشارك هذا الرمز مع أي شخص. صالح لمدة 5 دقائق.`,
          fetchImpl: params.fetchImpl,
        });

      if (response.ok) {
        return {
          delivered: true,
          provider: provider.kind,
          failures,
        };
      }

      const category = provider.kind === "meta"
        ? await classifyMetaWhatsAppError(response)
        : await classifyOpenWaError(response);
      failures.push({
        provider: provider.kind,
        status: response.status,
        category,
        networkError: false,
      });
    } catch (error) {
      failures.push({
        provider: provider.kind,
        status: null,
        category: error instanceof Error ? error.message : "network_error",
        networkError: true,
      });
    }
  }

  return { delivered: false, failures };
}
