// The receipt photo of a store cash entry: who may attach it, and linking it.

export const storeCashEntity = "store_cash_entry";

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
 * and then its object must stay.
 */
async function discard(
  deleteFile: () => PromiseLike<{ error: unknown }>,
  removeObject: () => PromiseLike<{ error: unknown }>,
): Promise<void> {
  const { error: rowError } = await deleteFile();
  if (rowError) {
    console.error("[store-cash-receipt] could not delete the unlinked file row", rowError);
    return;
  }
  const { error: objectError } = await removeObject();
  if (objectError) console.error("[store-cash-receipt] could not remove the unlinked object", objectError);
}
