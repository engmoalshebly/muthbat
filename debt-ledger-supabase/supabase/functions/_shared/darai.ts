// Darai answers in the app's assistant. The app itself connects to the
// channel; only this server holds the channel secret, which signs who a person
// is and writes the profile Darai's inbox shows for them.
// Protocol: mobile/packages/darai_chat/docs/IDENTITY.md and CUSTOMER_PROFILE.md.

/** The channel in the app's own configuration (mobile/config). Not a secret. */
const CUSTOMERS = "https://darai-widget.prideidea.com/ws/embed/v1/appchat/channels/appchat_c1ef3e1c6887/customers";

/** Darai refuses a token that lives longer than 15 minutes; one minute is left for clocks that differ. */
export const IDENTITY_SECONDS = 14 * 60;

export const MAX_PHOTO_BYTES = 2 * 1024 * 1024;

/** One grey pixel. Darai's inbox keeps a photo until another one replaces it. */
const NO_PHOTO = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGN49OwVAAVgArM5MVJ1AAAAAElFTkSuQmCC";

export type DaraiProfile = { name?: string; phone?: string; photo?: ArrayBuffer };

function channelSecret(): string | null {
  return Deno.env.get("DARAI_CHANNEL_SECRET")?.trim() || null;
}

export function daraiConfigured(): boolean {
  return channelSecret() !== null;
}

function base64Url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

/** Proves to Darai that the holder is [userId]. */
export async function signIdentity(userId: string): Promise<string> {
  const text = new TextEncoder();
  const encode = (value: unknown) => base64Url(text.encode(JSON.stringify(value)));
  const unsigned = `${encode({ alg: "HS256", typ: "JWT" })}.${
    encode({ sub: userId, exp: Math.floor(Date.now() / 1000) + IDENTITY_SECONDS })
  }`;
  const key = await crypto.subtle.importKey("raw", text.encode(channelSecret()!), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return `${unsigned}.${base64Url(new Uint8Array(await crypto.subtle.sign("HMAC", key, text.encode(unsigned))))}`;
}

/** Null when Darai does not know [userId]. Errors carry the status only, never what was sent. */
async function call(method: string, userId: string, path = "", body?: string | ArrayBuffer | Uint8Array<ArrayBuffer>) {
  const response = await fetch(`${CUSTOMERS}/${encodeURIComponent(userId)}${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${channelSecret()}`,
      ...(typeof body === "string" ? { "Content-Type": "application/json" } : {}),
    },
    body,
    signal: AbortSignal.timeout(10_000),
  });
  if (response.status === 404) {
    await response.body?.cancel();
    return null;
  }
  if (!response.ok) {
    await response.body?.cancel();
    throw new Error(`Darai refused ${method}${path || " profile"} (${response.status})`);
  }
  return response;
}

async function hasPhoto(response: Response): Promise<boolean> {
  return (await response.json())?.data?.has_avatar === true;
}

async function erasePhoto(userId: string): Promise<void> {
  await call("PUT", userId, "/avatar", Uint8Array.from(atob(NO_PHOTO), (c) => c.charCodeAt(0)));
  await call("DELETE", userId, "/avatar");
}

/** Replaces the whole profile, so what is left out of [profile] is not kept. */
export async function saveDaraiProfile(userId: string, { name, phone, photo }: DaraiProfile): Promise<void> {
  if (!name && !phone && !photo) return;
  const saved = await call("PUT", userId, "", JSON.stringify({ name, phone }));
  if (!saved) throw new Error("Darai does not know the channel (404)");
  const hadPhoto = await hasPhoto(saved);
  if (photo) await call("PUT", userId, "/avatar", photo);
  else if (hadPhoto) await erasePhoto(userId);
}

/**
 * Takes the name, phone and photo of a closed account out of Darai. It has no
 * way to delete a customer, and its inbox ignores an empty phone, so the phone
 * is emptied through the custom field of the same name, which the inbox copies
 * over it. The conversation itself stays there.
 */
export async function forgetDaraiCustomer(userId: string): Promise<void> {
  if (!daraiConfigured()) return;
  const known = await call("GET", userId);
  if (!known) return;
  const hadPhoto = await hasPhoto(known);
  await call("PUT", userId, "", JSON.stringify({ name: "حساب محذوف", custom_fields: { phone: "" } }));
  if (hadPhoto) await erasePhoto(userId);
}
