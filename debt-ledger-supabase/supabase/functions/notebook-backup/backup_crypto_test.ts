import { decryptBackup, encryptBackup, fromBase64, fromBytea, toBase64, toBytea } from "./backup_crypto.ts";

const key = toBase64(new Uint8Array(32).fill(7));
const content = new TextEncoder().encode("دفتر أحمد ".repeat(20000));

function same(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && a.every((byte, i) => byte === b[i]);
}
async function refused(open: () => Promise<unknown>, why: string): Promise<void> {
  try {
    await open();
  } catch {
    return;
  }
  throw new Error(`opened although ${why}`);
}

Deno.test("a copy opens for its account and for nobody else", async () => {
  const stored = fromBytea(toBytea(await encryptBackup(content, "user-a", key)));
  if (!same(await decryptBackup(stored, "user-a", key), content)) throw new Error("content changed");
  await refused(() => decryptBackup(stored, "user-b", key), "the account differs");
  await refused(() => decryptBackup(stored, "user-a", toBase64(new Uint8Array(32).fill(8))), "the key differs");
  stored[stored.length - 1] ^= 1;
  await refused(() => decryptBackup(stored, "user-a", key), "it was altered");
});

Deno.test("equal notebooks do not look equal, and base64 survives large content", async () => {
  if (same(await encryptBackup(content, "u", key), await encryptBackup(content, "u", key))) {
    throw new Error("two copies are identical");
  }
  if (!same(fromBase64(toBase64(content)), content)) throw new Error("base64 changed the content");
});
