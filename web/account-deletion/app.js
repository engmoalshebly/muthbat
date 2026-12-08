import { config } from "./config.js";
import { countries, failureMessage, normalizePhone, phoneError, projectOrigin } from "./logic.js";

const form = document.getElementById("delete-form");
const dial = document.getElementById("dial");
const phone = document.getElementById("phone");
const password = document.getElementById("password");
const understood = document.getElementById("understood");
const submit = document.getElementById("submit");
const status = document.getElementById("status");
const done = document.getElementById("done");
const support = document.getElementById("support");

for (const country of countries) {
  const option = document.createElement("option");
  option.value = country.dialCode;
  option.textContent = `${country.name} (${country.dialCode.replace("+", "")}+)`;
  dial.append(option);
}

if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(config.supportEmail)) {
  const link = document.getElementById("support-link");
  link.href = `mailto:${config.supportEmail}`;
  link.textContent = config.supportEmail;
  support.hidden = false;
}

const origin = projectOrigin(config.supabaseUrl);
const baseHeaders = { apikey: config.publishableKey, "content-type": "application/json" };

function show(message, kind) {
  status.textContent = message;
  status.className = `status ${kind}`;
  status.hidden = !message;
}

function setBusy(busy) {
  submit.disabled = busy;
  submit.textContent = busy ? "جارٍ الحذف…" : "حذف حسابي نهائيًا";
  for (const field of [dial, phone, password, understood]) field.disabled = busy;
}

/** A JSON request that never throws: status 0 means no response arrived. */
async function post(path, body, token) {
  try {
    const response = await fetch(`${origin}${path}`, {
      method: "POST",
      headers: token ? { ...baseHeaders, authorization: `Bearer ${token}` } : baseHeaders,
      body: JSON.stringify(body),
      cache: "no-store",
      credentials: "omit",
      referrerPolicy: "no-referrer",
      signal: AbortSignal.timeout(30000),
    });
    let data = null;
    try {
      data = await response.json();
    } catch {
      // A body is not required to act on the status.
    }
    return { status: response.status, data };
  } catch {
    return { status: 0, data: null };
  }
}

async function deleteAccount() {
  const problem = phoneError(phone.value, dial.value);
  if (problem) return show(problem, "error");
  if (!password.value) return show("أدخل كلمة المرور لتأكيد الحذف.", "error");
  if (!understood.checked) return show("أكّد أنك تفهم أن الحذف نهائي.", "error");
  if (!origin) return show("الصفحة غير مهيأة. راسل الدعم.", "error");

  setBusy(true);
  show("", "info");
  const secret = password.value;
  const signIn = await post("/auth/v1/token?grant_type=password", {
    phone: normalizePhone(phone.value, dial.value),
    password: secret,
  });
  const token = signIn.data?.access_token;
  if (signIn.status !== 200 || typeof token !== "string") {
    setBusy(false);
    return show(
      failureMessage("sign-in", signIn.status === 200 ? 500 : signIn.status, signIn.data?.error_code),
      "error",
    );
  }

  const removal = await post(
    "/functions/v1/delete-account",
    { password: secret, confirm: "DELETE_MY_ACCOUNT" },
    token,
  );
  if (removal.status === 200 && removal.data?.success === true) {
    password.value = "";
    form.hidden = true;
    done.hidden = false;
    done.focus();
    return;
  }
  // The account still exists: end the session this page opened.
  await post("/auth/v1/logout?scope=local", {}, token);
  setBusy(false);
  show(failureMessage("delete", removal.status, removal.data?.error?.code), "error");
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  deleteAccount();
});
