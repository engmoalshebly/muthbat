// Encrypts a notebook copy before it reaches the database. The key is derived
// from the contact key for this purpose alone, so neither can stand in for the
// other, and each copy is bound to its account: moved to another account's row
// it no longer opens.

const encoder = new TextEncoder();
const buffer = (value: Uint8Array): ArrayBuffer => value.slice().buffer as ArrayBuffer;

export function fromBase64(value: string): Uint8Array {
  const raw = atob(value);
  const bytes = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  return bytes;
}

export function toBase64(bytes: Uint8Array): string {
  const parts: string[] = [];
  for (let i = 0; i < bytes.length; i += 0x8000) {
    parts.push(String.fromCharCode(...bytes.subarray(i, i + 0x8000)));
  }
  return btoa(parts.join(""));
}

const HEX = Array.from({ length: 256 }, (_, i) => i.toString(16).padStart(2, "0"));

export function toBytea(bytes: Uint8Array): string {
  const parts = new Array<string>(bytes.length);
  for (let i = 0; i < bytes.length; i++) parts[i] = HEX[bytes[i]];
  return `\\x${parts.join("")}`;
}

export function fromBytea(value: string): Uint8Array {
  if (!/^\\x(?:[0-9a-f]{2})+$/i.test(value)) throw new Error("invalid_backup_ciphertext");
  const bytes = new Uint8Array((value.length - 2) / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = Number.parseInt(value.substr(2 + i * 2, 2), 16);
  return bytes;
}

async function backupKey(masterKey: string, usage: KeyUsage): Promise<CryptoKey> {
  const raw = fromBase64(masterKey);
  if (raw.byteLength !== 32) throw new Error("invalid_backup_key");
  const base = await crypto.subtle.importKey("raw", buffer(raw), "HKDF", false, ["deriveKey"]);
  return await crypto.subtle.deriveKey(
    {
      name: "HKDF",
      hash: "SHA-256",
      salt: new ArrayBuffer(0),
      info: buffer(encoder.encode("muthbat:notebook-backup:v1")),
    },
    base,
    { name: "AES-GCM", length: 256 },
    false,
    [usage],
  );
}

export async function encryptBackup(content: Uint8Array, userId: string, masterKey: string): Promise<Uint8Array> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-GCM", iv: buffer(iv), additionalData: buffer(encoder.encode(userId)) },
      await backupKey(masterKey, "encrypt"),
      buffer(content),
    ),
  );
  const payload = new Uint8Array(iv.length + sealed.length);
  payload.set(iv);
  payload.set(sealed, iv.length);
  return payload;
}

export async function decryptBackup(payload: Uint8Array, userId: string, masterKey: string): Promise<Uint8Array> {
  return new Uint8Array(
    await crypto.subtle.decrypt(
      {
        name: "AES-GCM",
        iv: buffer(payload.subarray(0, 12)),
        additionalData: buffer(encoder.encode(userId)),
      },
      await backupKey(masterKey, "decrypt"),
      buffer(payload.subarray(12)),
    ),
  );
}
