// Public client settings for the account-deletion page. Both values are safe
// to publish: the key is the project's publishable (anon) key, and every
// request is still authorised by the user's own sign-in. Never put a
// service-role key or any other secret in this file.
export const config = Object.freeze({
  supabaseUrl: "https://voiquyauuitfqwgssmek.supabase.co",
  publishableKey: "sb_publishable_H2HBXVjlHQyMvv1U1-rPcw_nuWNTJfa",
  // Centralized support email for the web portal (shown to people who
  // cannot sign in, and used across Privacy & Terms pages).
  supportEmail: "support@muthbat.app",
});
