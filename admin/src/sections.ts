import type { IconName } from './Icon';
import type { Screen } from './logic';

/** The one name, line and icon of each section, for the side list and the top bar. */
export const sections: Record<Screen, { title: string; note: string; icon: IconName }> = {
  home: { title: 'الرئيسية', note: 'ملخص المنصة وما ينتظر إجراءً', icon: 'home' },
  support: { title: 'الدعم', note: 'رسائل المستخدمين، الأقدم انتظارًا أولًا', icon: 'support' },
  cases: { title: 'البلاغات', note: 'بلاغات المستخدمين، والاعتراضات المرفوعة إلى المنصة', icon: 'flag' },
  payments: { title: 'المدفوعات', note: 'تحويلات الاشتراكات والمحافظ التي تستقبلها', icon: 'card' },
  codes: { title: 'أكواد التفعيل', note: 'دفعات الأكواد التي يبيعها الوكلاء', icon: 'ticket' },
  people: { title: 'المستخدمون', note: 'الحسابات ومتاجرها وخططها', icon: 'user' },
  health: { title: 'صحة النظام', note: 'الأرصدة والإشعارات والمهام المجدولة', icon: 'pulse' },
  settings: { title: 'الإعدادات', note: 'الخطط والاشتراك والرسائل العامة', icon: 'settings' },
  staff: { title: 'الموظفون', note: 'من يدخل المنصة، وبأي دور', icon: 'team' },
  log: { title: 'سجل الإجراءات', note: 'كل ما نُفّذ من المنصة، ولا يُعدَّل أو يُحذف', icon: 'log' },
};

export const groups: { title?: string; screens: Screen[] }[] = [
  { screens: ['home'] },
  { title: 'العمل اليومي', screens: ['support', 'cases', 'payments', 'codes', 'people'] },
  { title: 'إدارة المنصة', screens: ['health', 'settings', 'staff', 'log'] },
];
