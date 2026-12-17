import { config } from "../account-deletion/config.js";
import { projectOrigin } from "../account-deletion/logic.js";
import {
  extractInitialCode,
  normalizeVerificationCode,
  verificationCodeError,
  verifyFailureMessage,
} from "./logic.js";

const form = document.getElementById("verify-form");
const codeInput = document.getElementById("code");
const submitBtn = document.getElementById("submit");
const statusEl = document.getElementById("status");
const resultSection = document.getElementById("result");
const resultBadge = document.getElementById("result-badge");
const resultTitle = document.getElementById("result-title");
const resultMessage = document.getElementById("result-message");
const resultTable = document.getElementById("result-table");
const resGenerated = document.getElementById("res-generated");
const resPeriod = document.getElementById("res-period");
const resBalance = document.getElementById("res-balance");
const resDocument = document.getElementById("res-document");
const resHash = document.getElementById("res-hash");

const origin = projectOrigin(config.supabaseUrl);

function showStatus(message, kind) {
  statusEl.textContent = message;
  statusEl.className = `status ${kind}`;
  statusEl.hidden = !message;
}

function setBusy(busy) {
  submitBtn.disabled = busy;
  codeInput.disabled = busy;
  submitBtn.textContent = busy ? "جارٍ التحقق…" : "تحقق من الكشف";
}

function formatDate(iso) {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleDateString("ar-EG", {
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  });
}

function formatDateTime(iso) {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleString("ar-EG");
}

function renderResult(data) {
  resultSection.hidden = false;
  if (data && data.valid === true) {
    resultBadge.textContent = "كشف أصلي وموثق";
    resultBadge.className = "verify-badge verify-badge-ok";
    resultTitle.textContent = "تم التحقق من صحة كشف الحساب";
    resultMessage.textContent =
      "يطابق هذا الرمز سجلًا رسميًا محفوظًا على خوادم منصة مُثبَت.";
    resultTable.hidden = false;
    resGenerated.textContent = formatDateTime(data.generatedAt);
    resPeriod.textContent = `${formatDate(data.periodFrom)} ← ${formatDate(data.periodTo)}`;
    resBalance.textContent = `${data.closingBalance} ${data.currencyCode || ""}`;
    resDocument.textContent = data.hasDocument
      ? "نسخة PDF محفوظة"
      : "سجل رقمي موثق";
    resHash.textContent = data.documentHash || "—";
  } else {
    resultBadge.textContent = "غير موجود";
    resultBadge.className = "verify-badge verify-badge-missing";
    resultTitle.textContent = "لم يتم العثور على كشف بهذا الرمز";
    resultMessage.textContent =
      "تأكد من الرمز المطبوع على كشف الحساب، أو قد يكون الكشف محليًا غير مزامن بعد.";
    resultTable.hidden = true;
  }
  resultSection.focus();
}

async function verifyCode() {
  const normalized = normalizeVerificationCode(codeInput.value);
  codeInput.value = normalized;
  const err = verificationCodeError(normalized);
  if (err) {
    resultSection.hidden = true;
    return showStatus(err, "error");
  }
  if (!origin) {
    return showStatus("البوابة غير مهيأة. تواصل مع الدعم.", "error");
  }

  setBusy(true);
  showStatus("", "info");
  resultSection.hidden = true;

  try {
    const response = await fetch(`${origin}/functions/v1/verify-statement`, {
      method: "POST",
      headers: {
        apikey: config.publishableKey,
        "content-type": "application/json",
      },
      body: JSON.stringify({ code: normalized }),
      cache: "no-store",
      credentials: "omit",
      referrerPolicy: "no-referrer",
      signal: AbortSignal.timeout(20000),
    });
    let data = null;
    try {
      data = await response.json();
    } catch {
      data = null;
    }
    setBusy(false);
    if (response.status !== 200 || !data) {
      return showStatus(
        verifyFailureMessage(response.status, data?.error?.code),
        "error",
      );
    }
    renderResult(data);
  } catch {
    setBusy(false);
    showStatus(verifyFailureMessage(0, null), "error");
  }
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  verifyCode();
});

const initial = extractInitialCode(window.location.search, window.location.hash);
if (initial) {
  codeInput.value = initial;
  verifyCode();
}
