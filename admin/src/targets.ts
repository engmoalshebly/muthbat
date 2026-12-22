// The projects this panel can manage. The keys are the publishable ones: they
// grant nothing by themselves, every request is authorised by the signed-in
// person.
export const targets = {
  staging: {
    label: 'بيئة الاختبار',
    supabaseUrl: 'https://sgnbtrcbllnffcyzsjei.supabase.co',
    publishableKey: 'sb_publishable_FCoMw-maX6ZjV123PIly5w_ZsfEwsUW',
  },
  production: {
    label: 'الإنتاج',
    supabaseUrl: 'https://voiquyauuitfqwgssmek.supabase.co',
    publishableKey: 'sb_publishable_H2HBXVjlHQyMvv1U1-rPcw_nuWNTJfa',
  },
};

export type TargetName = keyof typeof targets;
