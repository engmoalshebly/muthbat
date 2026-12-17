#!/usr/bin/env node
/**
 * Operational CLI tool for managing `public.account_service_requests`
 * (support tickets, data exports, and deletion inquiries) via Supabase PostgREST.
 *
 * Usage:
 *   SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... node tools/manage-account-service-requests.mjs list [--status pending|in_progress|completed|cancelled|all]
 *   SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... node tools/manage-account-service-requests.mjs respond <request_id> --status <in_progress|completed|cancelled> --response "<reply>"
 *   SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... node tools/manage-account-service-requests.mjs export-user <user_id> [--out user-export.json]
 */
import { writeFileSync } from 'node:fs';

const args = process.argv.slice(2);

function printHelp() {
  console.log(`Muthbat Account Service Requests CLI

Commands:
  list [--status pending|in_progress|completed|cancelled|all]
      List account service requests with user profile display names.

  respond <request_id> --status <in_progress|completed|cancelled> --response "<text>"
      Update request status and reply text. Automatically sets handled_at when completed/cancelled.

  export-user <user_id> [--out <path.json>]
      Export a user's profile, consents, businesses, customers, and service requests as JSON.

Environment variables:
  SUPABASE_URL
  SUPABASE_SERVICE_ROLE_KEY`);
}

if (args.length === 0 || args.includes('--help') || args.includes('-h')) {
  printHelp();
  process.exit(0);
}

const supabaseUrl = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY || '';
if (!supabaseUrl || !serviceKey) {
  console.error('Error: SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set.');
  process.exit(1);
}

function flagValue(name) {
  const idx = args.indexOf(name);
  if (idx === -1 || idx + 1 >= args.length) return null;
  return args[idx + 1];
}

async function api(path, options = {}) {
  const res = await fetch(`${supabaseUrl}/rest/v1/${path}`, {
    ...options,
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      'Content-Type': 'application/json',
      ...(options.headers || {}),
    },
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = text;
  }
  if (!res.ok) {
    throw new Error(`HTTP ${res.status}: ${typeof json === 'string' ? json : JSON.stringify(json)}`);
  }
  return json;
}

const cmd = args[0];

if (cmd === 'list') {
  const status = flagValue('--status') || 'pending';
  const filter = status === 'all' ? '' : `&status=eq.${encodeURIComponent(status)}`;
  const rows = await api(
    `account_service_requests?select=id,user_id,kind,status,message,response,created_at,handled_at&order=created_at.asc${filter}`,
  );
  if (rows.length === 0) {
    console.log(`No requests found (status=${status}).`);
    process.exit(0);
  }
  const userIds = [...new Set(rows.map((r) => r.user_id))];
  const profiles = await api(
    `profiles?select=id,display_name,customer_display_name,user_type&id=in.(${userIds.join(',')})`,
  );
  const profileMap = new Map(profiles.map((p) => [p.id, p]));
  for (const r of rows) {
    const p = profileMap.get(r.user_id) || {};
    console.log(JSON.stringify({
      id: r.id,
      user_id: r.user_id,
      name: p.display_name || null,
      customer_name: p.customer_display_name || null,
      kind: r.kind,
      status: r.status,
      created_at: r.created_at,
      handled_at: r.handled_at,
      message: r.message,
      response: r.response,
    }));
  }
} else if (cmd === 'respond') {
  const id = args[1];
  const status = flagValue('--status') || 'completed';
  const response = flagValue('--response');
  if (!id || !['in_progress', 'completed', 'cancelled'].includes(status) || response === null) {
    console.error('Usage: respond <id> --status <in_progress|completed|cancelled> --response "<text>"');
    process.exit(1);
  }
  const patch = {
    status,
    response,
    ...(status === 'completed' || status === 'cancelled'
      ? { handled_at: new Date().toISOString() }
      : {}),
  };
  const updated = await api(`account_service_requests?id=eq.${encodeURIComponent(id)}`, {
    method: 'PATCH',
    headers: { Prefer: 'return=representation' },
    body: JSON.stringify(patch),
  });
  console.log(JSON.stringify(updated, null, 2));
} else if (cmd === 'export-user') {
  const userId = args[1];
  const out = flagValue('--out');
  if (!userId) {
    console.error('Usage: export-user <user_id> [--out <file.json>]');
    process.exit(1);
  }
  const [profile, consents, businesses, customers, requests] = await Promise.all([
    api(`profiles?id=eq.${encodeURIComponent(userId)}`),
    api(`user_consents?user_id=eq.${encodeURIComponent(userId)}&order=created_at.desc`),
    api(`businesses?owner_user_id=eq.${encodeURIComponent(userId)}`),
    api(`customers?user_id=eq.${encodeURIComponent(userId)}`),
    api(`account_service_requests?user_id=eq.${encodeURIComponent(userId)}&order=created_at.desc`),
  ]);
  const bundle = JSON.stringify(
    { exportedAt: new Date().toISOString(), userId, profile, consents, businesses, customers, requests },
    null,
    2,
  );
  if (out) {
    writeFileSync(out, bundle, 'utf8');
    console.log(`Exported user data to ${out}`);
  } else {
    console.log(bundle);
  }
} else {
  printHelp();
  process.exit(1);
}
