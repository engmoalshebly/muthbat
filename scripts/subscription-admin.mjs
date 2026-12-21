#!/usr/bin/env node
/**
 * Operator CLI for Muthbat subscriptions & payments (service_role).
 *
 * Required env:
 *   SUPABASE_URL
 *   SUPABASE_SERVICE_ROLE_KEY
 *
 * Commands:
 *   pending-payments
 *   approve <requestId> [note]
 *   reject <requestId> <note>
 *   create-codes <plan:merchant|pro|wholesale> <days> <count> [agent] [note]
 *   revoke-code <code>
 *   grant <userId> <plan> <periodEndIso|null> [note]
 *   set-wallet <code> <accountName> <accountNumber> <true|false> [instructions]
 */

const SUPABASE_URL = process.env.SUPABASE_URL?.replace(/\/+$/, "");
const SERVICE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;

if (!SUPABASE_URL || !SERVICE_KEY) {
  console.error("Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY first.");
  process.exit(1);
}

const headers = {
  apikey: SERVICE_KEY,
  Authorization: `Bearer ${SERVICE_KEY}`,
  "Content-Type": "application/json",
};

async function rpc(name, body) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers,
    body: JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`RPC ${name} failed (${res.status}): ${text}`);
  return text ? JSON.parse(text) : null;
}

async function rest(path, options = {}) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
    ...options,
    headers: { ...headers, ...(options.headers ?? {}) },
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`REST ${path} failed (${res.status}): ${text}`);
  return text ? JSON.parse(text) : null;
}

const [cmd, ...args] = process.argv.slice(2);

try {
  switch (cmd) {
    case "pending-payments": {
      const rows = await rest(
        "subscription_payment_requests?status=eq.pending&order=created_at.asc&select=id,user_id,plan_code,billing_period,method_code,amount,currency_code,expected_usd,transfer_reference,payer_note,created_at",
      );
      console.log(JSON.stringify(rows, null, 2));
      break;
    }
    case "approve": {
      const [id, ...noteParts] = args;
      if (!id) throw new Error("Usage: approve <requestId> [note]");
      const res = await rpc("service_review_subscription_payment", {
        p_request_id: id,
        p_approve: true,
        p_note: noteParts.join(" ") || null,
      });
      console.log(JSON.stringify(res, null, 2));
      break;
    }
    case "reject": {
      const [id, ...noteParts] = args;
      const note = noteParts.join(" ").trim();
      if (!id || !note) throw new Error("Usage: reject <requestId> <note>");
      const res = await rpc("service_review_subscription_payment", {
        p_request_id: id,
        p_approve: false,
        p_note: note,
      });
      console.log(JSON.stringify(res, null, 2));
      break;
    }
    case "create-codes": {
      const [plan, days, count, agent, ...noteParts] = args;
      if (!plan || !days || !count) {
        throw new Error(
          "Usage: create-codes <plan> <days> <count> [agent] [note]",
        );
      }
      const rows = await rpc("service_create_activation_codes", {
        p_plan_code: plan,
        p_duration_days: Number(days),
        p_count: Number(count),
        p_agent_name: agent || null,
        p_note: noteParts.join(" ") || null,
      });
      console.log(JSON.stringify(rows, null, 2));
      break;
    }
    case "revoke-code": {
      const [code] = args;
      if (!code) throw new Error("Usage: revoke-code <code>");
      const ok = await rpc("service_revoke_activation_code", { p_code: code });
      console.log(JSON.stringify({ revoked: ok }));
      break;
    }
    case "grant": {
      const [userId, plan, periodEnd, ...noteParts] = args;
      if (!userId || !plan || !periodEnd) {
        throw new Error("Usage: grant <userId> <plan> <periodEndIso|null> [note]");
      }
      const res = await rpc("service_grant_subscription", {
        p_user_id: userId,
        p_plan_code: plan,
        p_period_end: periodEnd === "null" ? null : periodEnd,
        p_source: "manual",
        p_note: noteParts.join(" ") || null,
      });
      console.log(JSON.stringify(res, null, 2));
      break;
    }
    case "set-wallet": {
      const [code, accountName, accountNumber, active, ...instrParts] = args;
      if (!code || !accountName || !accountNumber || !active) {
        throw new Error(
          "Usage: set-wallet <code> <accountName> <accountNumber> <true|false> [instructions]",
        );
      }
      const res = await rest(
        `subscription_payment_methods?code=eq.${encodeURIComponent(code)}`,
        {
          method: "PATCH",
          headers: { Prefer: "return=representation" },
          body: JSON.stringify({
            account_name: accountName,
            account_number: accountNumber,
            is_active: active === "true",
            instructions_ar: instrParts.join(" ") || null,
            updated_at: new Date().toISOString(),
          }),
        },
      );
      console.log(JSON.stringify(res, null, 2));
      break;
    }
    default:
      console.error(
        "Unknown command. Supported: pending-payments, approve, reject, create-codes, revoke-code, grant, set-wallet",
      );
      process.exit(1);
  }
} catch (err) {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
}
