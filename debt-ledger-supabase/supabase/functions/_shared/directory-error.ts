/**
 * What the database refused while adding a customer, as an answer the app can
 * act on. A refusal does not change when the request is sent again, so it must
 * not be a 5xx: the app retries those without end, and everything recorded for
 * that customer waits behind the request.
 *
 * Returns null when the failure may be temporary.
 */
export type DirectoryRefusal = { status: number; code: string; message: string };

export function directoryRefusal(error: unknown): DirectoryRefusal | null {
  if (typeof error !== "object" || error === null || !("code" in error)) return null;
  const sqlState = String((error as { code: unknown }).code);
  const reason = "message" in error ? String((error as { message: unknown }).message) : "";
  if (sqlState === "42501") {
    return { status: 403, code: "forbidden", message: "لا تملك صلاحية إضافة العميل." };
  }
  // Two requests for one phone met: sent again, this one is given the customer
  // that now exists.
  if (reason === "customer_exists") return null;
  if (reason === "store_suspended") {
    return { status: 422, code: "store_suspended", message: "المتجر موقوف مؤقتًا." };
  }
  if (reason === "Business is not active") {
    return { status: 422, code: "business_inactive", message: "المتجر مغلق." };
  }
  // 22: bad value, 23: broken constraint, P0: raised by a function,
  // 55000: the record is not in a state that allows it. Lock and connection
  // failures (40, 08, 53, 57, 55P03) are left to be retried.
  if (/^(22|23|P0)[0-9A-Z]{3}$/.test(sqlState) || sqlState === "55000") {
    return { status: 422, code: "invalid_request", message: "راجع بيانات العميل أو تعارض رقم الهاتف." };
  }
  return null;
}
