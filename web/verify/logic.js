// Pure helpers for statement verification portal. Tested with `node --test`.

export function normalizeVerificationCode(raw) {
  return String(raw || "").trim().replace(/\s+/g, "").toUpperCase();
}

export function verificationCodeError(raw) {
  const code = normalizeVerificationCode(raw);
  if (!code) return "أدخل رمز التحقق المطبوع على كشف الحساب.";
  if (!/^[A-Z0-9-]{8,64}$/.test(code)) {
    return "صيغة رمز التحقق غير صالحة (8 إلى 64 حرفًا وأرقامًا وشرطات).";
  }
  return "";
}

export function extractInitialCode(search, hash) {
  try {
    if (search) {
      const params = new URLSearchParams(search);
      const fromQuery = normalizeVerificationCode(params.get("code") || "");
      if (fromQuery) return fromQuery;
    }
    if (hash && hash.includes("code=")) {
      const params = new URLSearchParams(hash.replace(/^#/, ""));
      return normalizeVerificationCode(params.get("code") || "");
    }
  } catch {
    return "";
  }
  return "";
}

export function verifyFailureMessage(status, errorCode) {
  if (status === 0) {
    return "تعذر الاتصال بالخادم. تحقق من اتصال الإنترنت وأعد المحاولة.";
  }
  if (status === 422 || errorCode === "invalid_code") {
    return "رمز التحقق غير صالح. تأكد من كتابة الرمز كاملًا كما يظهر في الكشف.";
  }
  if (status === 429 || errorCode === "rate_limited") {
    return "محاولات تحقق كثيرة خلال وقت قصير. انتظر قليلًا ثم أعد المحاولة.";
  }
  return "تعذر التحقق من الكشف حاليًا. أعد المحاولة بعد قليل.";
}
