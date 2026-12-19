// Every link, contact detail and open decision for the site lives here,
// so a change is made once. Values marked TODO are still to be decided.

export const site = {
  name: 'مُثبَت',
  nameLatin: 'MUTHBAT',
  slogan: 'كل حق… مُثبَت',
  description:
    'سجّل الديون والدفعات، واعرف ما لك وما عليك بوضوح. سجل موثق للتاجر والزبون يعمل حتى دون إنترنت.',
  url: 'https://muthbat.app',
  supportEmail: 'support@muthbat.app',

  // TODO: the Google Play listing URL, once the app is published.
  playStoreUrl: null as string | null,

  // TODO: decide the pricing policy. When true, buttons read "حمّل التطبيق مجانًا".
  isFree: null as boolean | null,

  // TODO: a support WhatsApp number in international format, e.g. 9677XXXXXXXX.
  supportWhatsApp: null as string | null,

  // TODO: the promised reply time, e.g. "خلال يوم عمل". Hidden while null.
  responseTime: null as string | null,
} as const;

export const downloadLabel = site.isFree ? 'حمّل التطبيق مجانًا' : 'حمّل التطبيق';

export type NavLink = { label: string; href: string };

export const mainNav: NavLink[] = [
  { label: 'المميزات', href: '/features' },
  { label: 'الأمان', href: '/security' },
  { label: 'الأسئلة الشائعة', href: '/faq' },
  { label: 'التحقق من كشف', href: '/verify/' },
];

export const solutionsNav: (NavLink & { note: string })[] = [
  { label: 'لأصحاب المحلات', href: '/merchants', note: 'نظّم حسابات عملائك' },
  { label: 'للزبائن', href: '/customers', note: 'حساباتك لدى المحلات' },
  { label: 'للأفراد', href: '/personal', note: 'دفتر شخصي دون تسجيل' },
];

export const footerColumns: { title: string; links: NavLink[] }[] = [
  {
    title: 'المنتج',
    links: [
      { label: 'المميزات', href: '/features' },
      { label: 'لأصحاب المحلات', href: '/merchants' },
      { label: 'للزبائن', href: '/customers' },
      { label: 'للأفراد', href: '/personal' },
      { label: 'الأمان', href: '/security' },
    ],
  },
  {
    title: 'المساعدة',
    links: [
      { label: 'الأسئلة الشائعة', href: '/faq' },
      { label: 'التحقق من كشف حساب', href: '/verify/' },
      { label: 'من نحن', href: '/about' },
      { label: 'تواصل معنا', href: '/contact' },
    ],
  },
  {
    title: 'القانونية',
    links: [
      { label: 'سياسة الخصوصية', href: '/privacy/' },
      { label: 'شروط الاستخدام', href: '/terms/' },
      { label: 'حذف الحساب', href: '/account-deletion/' },
    ],
  },
];
