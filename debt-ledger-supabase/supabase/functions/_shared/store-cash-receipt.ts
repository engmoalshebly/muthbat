// The receipt photo of a store cash entry: who may attach it, and linking it.

export const storeCashEntity = "store_cash_entry";

/** The service client. It carries no database types, so none are claimed here. */
// deno-lint-ignore no-explicit-any
type AdminClient = any;

export type StoreCashReceiptEntry = {
  created_by_user_id: string;
  voided_at: string | null;
  receipt_file_id: string | null;
};

/**
 * The store's owner, admin or accountant, or the cashier who recorded the entry,
 * each while still active. A live entry takes one receipt, once.
 */
export function mayAttachStoreCashReceipt(
  entry: StoreCashReceiptEntry | null,
  member: { role: string; status: string } | null,
  userId: string,
): boolean {
  if (!entry || entry.voided_at !== null || entry.receipt_file_id !== null) return false;
  if (!member || member.status !== "active") return false;
  if (["owner", "admin", "accountant"].includes(member.role)) return true;
  return member.role === "cashier" && entry.created_by_user_id === userId;
}

/** Reads the entry and the caller's membership of its store, then decides. */
export async function canAttachStoreCashReceipt(admin: AdminClient, userId: string, entryId: string): Promise<boolean> {
  const { data: entry, error } = await admin.from("store_cash_entries")
    .select("business_id,created_by_user_id,voided_at,receipt_file_id").eq("id", entryId).maybeSingle();
  // A failed read says nothing about the caller: the upload may be tried again.
  if (error) throw error;
  if (!entry) return false;
  const { data: member, error: memberError } = await admin.from("business_members").select("role,status")
    .eq("business_id", entry.business_id).eq("user_id", userId).maybeSingle();
  if (memberError) throw memberError;
  return mayAttachStoreCashReceipt(entry, member, userId);
}

/** Who the file belongs to: the entry's store, and no customer. */
export async function storeCashFileOwner(
  admin: AdminClient,
  entryId: string,
): Promise<{ businessId: string; customerId: null }> {
  const { data: entry, error } = await admin.from("store_cash_entries").select("business_id").eq("id", entryId).single();
  if (error || !entry) throw error ?? new Error("store_cash_entry_not_found");
  return { businessId: entry.business_id, customerId: null };
}

/** Links the uploaded file while the entry is live and has none, else discards it. */
export function linkStoreCashReceipt(
  admin: AdminClient,
  upload: { entryId: string; fileId: string; bucketId: string; objectPath: string },
): Promise<boolean> {
  return linkReceiptOrDiscard({
    link: () => admin.from("store_cash_entries").update({ receipt_file_id: upload.fileId, has_receipt: true })
      .eq("id", upload.entryId).is("receipt_file_id", null).is("voided_at", null).select("id").maybeSingle(),
    deleteFile: () => admin.from("files").delete().eq("id", upload.fileId),
    removeObject: () => admin.storage.from(upload.bucketId).remove([upload.objectPath]),
  });
}

/**
 * Links a just-created file to its entry. A file left unlinked would be an
 * ordinary store file that every member can read, so it is discarded: false when
 * the entry no longer takes a receipt, a throw when the link itself failed.
 */
export async function linkReceiptOrDiscard(steps: {
  /** The conditional update; its data is null when no row matched. */
  link: () => PromiseLike<{ data: unknown; error: unknown }>;
  deleteFile: () => PromiseLike<{ error: unknown }>;
  removeObject: () => PromiseLike<{ error: unknown }>;
}): Promise<boolean> {
  let linked = false;
  try {
    const { data, error } = await steps.link();
    if (error) throw error;
    linked = Boolean(data);
  } finally {
    if (!linked) await discard(steps.deleteFile, steps.removeObject);
  }
  return linked;
}

/**
 * The row goes first: the database refuses to delete a file an entry points at,
 * and then its object must stay. Never throws, so the caller keeps the outcome
 * of the link.
 */
async function discard(
  deleteFile: () => PromiseLike<{ error: unknown }>,
  removeObject: () => PromiseLike<{ error: unknown }>,
): Promise<void> {
  try {
    const { error: rowError } = await deleteFile();
    if (rowError) {
      console.error("[store-cash-receipt] could not delete the unlinked file row", rowError);
      return;
    }
    const { error: objectError } = await removeObject();
    if (objectError) console.error("[store-cash-receipt] could not remove the unlinked object", objectError);
  } catch (error) {
    console.error("[store-cash-receipt] could not discard the unlinked upload", error);
  }
}
