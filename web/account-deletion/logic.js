// Pure helpers for the account-deletion page. No DOM and no network here, so
// the rules can be unit-tested. Phone rules mirror the mobile app's
// AuthValidators so the same number signs in on both.

export const countries = Object.freeze([
  { name: "اليمن", dialCode: "+967" },
  { name: "السعودية", dialCode: "+966" },
  { name: "مصر", dialCode: "+20" },
  { name: "الإمارات", dialCode: "+971" },
  { name: "عُمان", dialCode: "+968" },
  { name: "الكويت", dialCode: "+965" },
  { name: "قطر", dialCode: "+974" },
  { name: "البحرين", dialCode: "+973" },
  { name: "الأردن", dialCode: "+962" },
  { name: "العراق", dialCode: "+964" },
]);

/** Keeps digits only, converting Arabic-Indic and Persian digits to ASCII. */
export function normalizeDigits(value) {
  let out = "";
  for (const char of String(value)) {
    const code = char.codePointAt(0);
    if (code >= 0x0660 && code <= 0x0669) out += String(code - 0x0660);
    else if (code >= 0x06f0 && code <= 0x06f9) out += String(code - 0x06f0);
    else if (code >= 0x30 && code <= 0x39) out += char;
  }
  return out;
}

/** The E.164 number for what the person typed next to a country code. */
export function normalizePhone(raw, dialCode) {
  let digits = normalizeDigits(raw);
  const country = normalizeDigits(dialCode);
  if (String(raw).trim().startsWith("00")) digits = digits.slice(2);
  if (digits.startsWith(country) && digits.length > country.length + 6) {
    return `+${digits}`;
  }
  if (digits.startsWith("0")) digits = digits.slice(1);
  return `+${country}${digits}`;
}

/** An Arabic message when the phone cannot be used, otherwise null. */
export function phoneError(raw, dialCode) {
  const value = String(raw).trim();
  if (!value) return "يرجى إدخال رقم الهاتف";
  if (/[^0-9٠-٩۰-۹\s().+\-]/.test(value)) {
    return "رقم الهاتف يحتوي على أحرف أو رموز غير صحيحة";
  }
  const digits = normalizeDigits(normalizePhone(value, dialCode));
  if (digits.length < 8 || digits.length > 15) {
    return "يرجى إدخال رقم هاتف صحيح ومكتمل";
  }
  return null;
}

const nothingDeleted = "لم يُحذف شيء.";

/**
 * What to tell the person when a step fails. `stage` is "sign-in" or
 * "delete"; `status` is the HTTP status, or 0 when no response arrived.
 */
export function failureMessage(stage, status, code = "") {
  if (status === 0 && stage === "delete") {
    // The request may have reached the server before the connection dropped.
    return "انقطع الاتصال قبل تأكيد الحذف. أعد المحاولة: إن رُفض تسجيل الدخول فقد حُذف الحساب فعلًا.";
  }
  if (status === 0) {
    return `تعذر الاتصال بالخادم. تحقق من الإنترنت ثم أعد المحاولة. ${nothingDeleted}`;
  }
  if (status === 429 || code === "rate_limited" || code === "over_request_rate_limit") {
    return `محاولات كثيرة. حاول مجددًا بعد ساعة. ${nothingDeleted}`;
  }
  if (stage === "sign-in") {
    if (status === 400 || status === 401 || status === 403 || status === 422) {
      return `رقم الهاتف أو كلمة المرور غير صحيحة. ${nothingDeleted}`;
    }
    return `تعذر تسجيل الدخول الآن. حاول مجددًا لاحقًا. ${nothingDeleted}`;
  }
  if (code === "wrong_password") return `كلمة المرور غير صحيحة. ${nothingDeleted}`;
  if (code === "password_not_available") {
    return `هذا الحساب لا يملك كلمة مرور. احذفه من داخل التطبيق أو راسل الدعم. ${nothingDeleted}`;
  }
  if (status === 401) return `انتهت الجلسة. أعد المحاولة. ${nothingDeleted}`;
  // A server fault can stop half-way; repeating the request finishes the job.
  return "تعذر إكمال حذف الحساب. أعد المحاولة لإتمامه.";
}

/** The project origin, or null unless it is a plain https URL. */
export function projectOrigin(url) {
  try {
    const parsed = new URL(url);
    return parsed.protocol === "https:" ? parsed.origin : null;
  } catch {
    return null;
  }
}
