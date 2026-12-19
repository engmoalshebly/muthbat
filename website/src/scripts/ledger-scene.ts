// The 3D hero: a phone showing the app, receipts that fan out around it,
// and a gold seal that stamps the verified statement. Screens and receipts
// are drawn on 2D canvases (so Arabic text shapes correctly) and used as
// textures. All names and amounts are illustrative sample data.
import {
  ACESFilmicToneMapping,
  AmbientLight,
  CanvasTexture,
  CylinderGeometry,
  DirectionalLight,
  Group,
  Mesh,
  MeshBasicMaterial,
  MeshPhysicalMaterial,
  MeshStandardMaterial,
  PerspectiveCamera,
  PlaneGeometry,
  PMREMGenerator,
  RingGeometry,
  Scene,
  SphereGeometry,
  SRGBColorSpace,
  WebGLRenderer,
  type Object3D,
} from 'three';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';

export type SceneVariant = 'merchant' | 'customer' | 'personal';

const C = {
  brand: '#086452',
  dark: '#05483D',
  soft: '#E3F4EE',
  surface: '#F5F8F7',
  ink: '#182E2C',
  muted: '#506562',
  success: '#16845B',
  gold: '#E69A23',
  danger: '#B63743',
  dangerSoft: '#FBECEE',
  goldSoft: '#FDF1DE',
  line: '#DFE7E4',
};

const FAMILY = 'Tajawal, system-ui, sans-serif';
const font = (weight: number, size: number) => `${weight} ${size}px ${FAMILY}`;

type Ctx = CanvasRenderingContext2D;
type TextOpts = { weight?: number; size?: number; color?: string; align?: CanvasTextAlign };

function canvas(w: number, h: number) {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  const ctx = c.getContext('2d')!;
  ctx.direction = 'rtl';
  return { c, ctx };
}

function text(ctx: Ctx, s: string, x: number, y: number, o: TextOpts = {}) {
  ctx.font = font(o.weight ?? 400, o.size ?? 30);
  ctx.fillStyle = o.color ?? C.ink;
  ctx.textAlign = o.align ?? 'right';
  ctx.fillText(s, x, y);
  return ctx.measureText(s).width;
}

function box(ctx: Ctx, x: number, y: number, w: number, h: number, r: number, fill: string | CanvasGradient) {
  ctx.beginPath();
  ctx.roundRect(x, y, w, h, r);
  ctx.fillStyle = fill;
  ctx.fill();
}

/** An amount with its currency to the left of it, right-aligned at x. */
function money(ctx: Ctx, amount: string, currency: string, x: number, y: number, size: number, color: string) {
  const w = text(ctx, amount, x, y, { weight: 800, size, color });
  text(ctx, currency, x - w - size * 0.2, y, { weight: 500, size: size * 0.42, color });
}

function bell(ctx: Ctx, cx: number, cy: number, dot: boolean) {
  ctx.save();
  ctx.strokeStyle = C.muted;
  ctx.lineWidth = 5;
  ctx.lineJoin = 'round';
  ctx.beginPath();
  ctx.moveTo(cx - 15, cy + 10);
  ctx.quadraticCurveTo(cx - 15, cy - 17, cx, cy - 17);
  ctx.quadraticCurveTo(cx + 15, cy - 17, cx + 15, cy + 10);
  ctx.closePath();
  ctx.stroke();
  ctx.beginPath();
  ctx.moveTo(cx - 5, cy + 17);
  ctx.lineTo(cx + 5, cy + 17);
  ctx.stroke();
  if (dot) {
    ctx.fillStyle = C.gold;
    ctx.beginPath();
    ctx.arc(cx + 15, cy - 17, 8, 0, Math.PI * 2);
    ctx.fill();
  }
  ctx.restore();
}

function avatar(ctx: Ctx, cx: number, cy: number, letter: string) {
  ctx.fillStyle = C.soft;
  ctx.beginPath();
  ctx.arc(cx, cy, 40, 0, Math.PI * 2);
  ctx.fill();
  text(ctx, letter, cx, cy + 11, { weight: 700, size: 32, color: C.brand, align: 'center' });
}

function fab(ctx: Ctx, x: number, y: number, label: string) {
  ctx.font = font(700, 32);
  const w = ctx.measureText(label).width + 120;
  ctx.save();
  ctx.shadowColor = 'rgba(5,72,61,0.25)';
  ctx.shadowBlur = 30;
  ctx.shadowOffsetY = 10;
  box(ctx, x, y, w, 88, 44, C.gold);
  ctx.restore();
  text(ctx, label, x + w - 40, y + 56, { weight: 700, size: 32 });
  text(ctx, '+', x + 40, y + 58, { weight: 700, size: 40, align: 'left' });
}

// ---------- Phone screens (720 × 1540, the screen's aspect ratio) ----------

const SW = 720;
const SH = 1540;
const P = 44;
const R = SW - P;

function screenBase(ctx: Ctx) {
  ctx.beginPath();
  ctx.roundRect(0, 0, SW, SH, 92);
  ctx.clip();
  ctx.fillStyle = C.surface;
  ctx.fillRect(0, 0, SW, SH);
  text(ctx, '9:41', R - 10, 66, { weight: 700, size: 28 });
  text(ctx, '100%', P + 10, 66, { weight: 700, size: 26, align: 'left' });
  box(ctx, SW / 2 - 110, 30, 220, 54, 27, C.ink);
  box(ctx, SW / 2 - 110, SH - 34, 220, 10, 5, 'rgba(24,46,44,0.25)');
}

function drawMerchant(ctx: Ctx, mark: HTMLImageElement | null) {
  screenBase(ctx);
  if (mark) ctx.drawImage(mark, R - 64, 118, 64, 64);
  text(ctx, 'بقالة الأمانة', R - 82, 162, { weight: 700, size: 36 });
  box(ctx, P, 116, 68, 68, 22, '#fff');
  bell(ctx, P + 34, 150, true);

  // Balance card
  const g = ctx.createLinearGradient(P, 220, R, 600);
  g.addColorStop(0, C.brand);
  g.addColorStop(1, C.dark);
  box(ctx, P, 220, SW - 2 * P, 380, 48, g);
  ctx.save();
  ctx.beginPath();
  ctx.roundRect(P, 220, SW - 2 * P, 380, 48);
  ctx.clip();
  ctx.fillStyle = 'rgba(255,255,255,0.07)';
  ctx.beginPath();
  ctx.arc(P + 40, 230, 190, 0, Math.PI * 2);
  ctx.fill();
  ctx.restore();
  text(ctx, 'إجمالي المستحق لك', R - 36, 290, { size: 30, color: 'rgba(255,255,255,0.85)' });
  money(ctx, '20,500', 'ر.ي', R - 36, 392, 92, '#fff');
  const bw = 270;
  box(ctx, R - 36 - bw, 430, bw, 130, 28, 'rgba(3,52,44,0.55)');
  box(ctx, P + 36, 430, bw, 130, 28, 'rgba(3,52,44,0.55)');
  text(ctx, 'ديون هذا الشهر', R - 60, 480, { size: 26, color: 'rgba(255,255,255,0.8)' });
  text(ctx, '34,000', R - 60, 536, { weight: 800, size: 40, color: '#fff' });
  text(ctx, 'دفعات مستلمة', P + 36 + bw - 24, 480, { size: 26, color: 'rgba(255,255,255,0.8)' });
  text(ctx, '13,500', P + 36 + bw - 24, 536, { weight: 800, size: 40, color: '#fff' });

  // Customers
  text(ctx, 'عملاؤك', R, 680, { weight: 700, size: 34 });
  text(ctx, 'الأعلى مديونية', P, 680, { size: 24, color: C.muted, align: 'left' });
  const rows = [
    ['أحمد سالم', 'آخر حركة: اليوم', '12,500', C.danger],
    ['محل النور', 'آخر حركة: أمس', '8,000', C.danger],
    ['خالد عمر', 'الحساب مسدد', '0', C.success],
    ['سارة محمد', 'له رصيد مقدم', '1,500', C.brand],
  ];
  rows.forEach(([name, note, amount, color], i) => {
    const y = 712 + i * 154;
    box(ctx, P, y, SW - 2 * P, 136, 36, '#fff');
    avatar(ctx, R - 64, y + 68, name.slice(0, 1));
    text(ctx, name, R - 124, y + 60, { weight: 700, size: 32 });
    text(ctx, note, R - 124, y + 102, { size: 24, color: C.muted });
    text(ctx, amount, P + 30, y + 82, { weight: 800, size: 40, color, align: 'left' });
  });
  fab(ctx, P + 10, 1360, 'حركة جديدة');
}

function storeIcon(ctx: Ctx, x: number, y: number) {
  box(ctx, x, y, 72, 72, 22, C.soft);
  ctx.save();
  ctx.strokeStyle = C.brand;
  ctx.lineWidth = 5;
  ctx.lineJoin = 'round';
  ctx.strokeRect(x + 20, y + 32, 32, 24);
  ctx.beginPath();
  ctx.moveTo(x + 14, y + 32);
  ctx.lineTo(x + 20, y + 18);
  ctx.lineTo(x + 52, y + 18);
  ctx.lineTo(x + 58, y + 32);
  ctx.closePath();
  ctx.stroke();
  ctx.restore();
}

function drawCustomer(ctx: Ctx) {
  screenBase(ctx);
  text(ctx, 'مرحبًا', R, 146, { size: 26, color: C.muted });
  text(ctx, 'حساباتي لدى المحلات', R, 194, { weight: 700, size: 38 });
  box(ctx, P, 128, 68, 68, 22, '#fff');
  bell(ctx, P + 34, 162, true);

  const shops: [string, [string, string][], boolean][] = [
    ['بقالة الأمانة', [['12,500', 'ر.ي']], true],
    ['صيدلية الشفاء', [['3,200', 'ر.ي'], ['40', 'ر.س']], true],
    ['محل النور', [['0', 'ر.ي']], false],
  ];
  shops.forEach(([name, balances, owes], i) => {
    const y = 240 + i * 228;
    box(ctx, P, y, SW - 2 * P, 206, 40, '#fff');
    storeIcon(ctx, R - 96, y + 26);
    text(ctx, name, R - 116, y + 74, { weight: 700, size: 32 });
    box(ctx, P + 24, y + 34, 112, 50, 25, owes ? C.dangerSoft : C.soft);
    text(ctx, owes ? 'عليك' : 'مسدد', P + 80, y + 68, {
      weight: 700,
      size: 26,
      color: owes ? C.danger : C.success,
      align: 'center',
    });
    let x = R - 24;
    for (const [amount, cur] of balances) {
      ctx.font = font(800, 34);
      const aw = ctx.measureText(amount).width;
      ctx.font = font(500, 24);
      const cw = ctx.measureText(cur).width;
      const w = aw + cw + 48;
      box(ctx, x - w, y + 116, w, 64, 18, C.surface);
      text(ctx, amount, x - 18, y + 160, { weight: 800, size: 34 });
      text(ctx, cur, x - 18 - aw - 10, y + 160, { weight: 500, size: 24, color: C.muted });
      x -= w + 14;
    }
  });

  const y = 940;
  box(ctx, P, y, SW - 2 * P, 270, 40, '#fff');
  ctx.strokeStyle = C.line;
  ctx.lineWidth = 3;
  ctx.beginPath();
  ctx.roundRect(P, y, SW - 2 * P, 270, 40);
  ctx.stroke();
  text(ctx, 'آخر حركة في بقالة الأمانة', R - 30, y + 58, { weight: 700, size: 24, color: C.muted });
  text(ctx, 'كيس أرز 25 كجم', R - 30, y + 118, { size: 32 });
  text(ctx, '5,000', P + 30, y + 120, { weight: 800, size: 42, color: C.danger, align: 'left' });
  box(ctx, R - 30 - 170, y + 166, 170, 64, 32, C.surface);
  text(ctx, 'التفاصيل', R - 115, y + 208, { weight: 700, size: 26, align: 'center' });
  ctx.strokeStyle = 'rgba(182,55,67,0.45)';
  ctx.beginPath();
  ctx.roundRect(R - 30 - 170 - 20 - 150, y + 166, 150, 64, 32);
  ctx.stroke();
  text(ctx, 'اعتراض', R - 30 - 170 - 20 - 75, y + 208, { weight: 700, size: 26, color: C.danger, align: 'center' });
}

function drawPersonal(ctx: Ctx) {
  screenBase(ctx);
  text(ctx, 'دفتري الشخصي', R, 172, { weight: 700, size: 38 });
  box(ctx, P, 128, 196, 60, 30, C.soft);
  text(ctx, 'على جهازك', P + 98, 168, { weight: 700, size: 24, color: C.brand, align: 'center' });

  const half = (SW - 2 * P - 24) / 2;
  const g = ctx.createLinearGradient(R - half, 230, R, 430);
  g.addColorStop(0, C.brand);
  g.addColorStop(1, C.dark);
  box(ctx, R - half, 230, half, 210, 40, g);
  text(ctx, 'لك', R - 30, 296, { size: 30, color: 'rgba(255,255,255,0.85)' });
  text(ctx, '25,000', R - 30, 390, { weight: 800, size: 64, color: '#fff' });
  box(ctx, P, 230, half, 210, 40, '#fff');
  text(ctx, 'عليك', P + half - 30, 296, { size: 30, color: C.muted });
  text(ctx, '7,500', P + half - 30, 390, { weight: 800, size: 64, color: C.danger });

  text(ctx, 'الأشخاص', R, 530, { weight: 700, size: 34 });
  const people = [
    ['أخي محمد', '20,000', 'لك'],
    ['زميل العمل سالم', '5,000', 'لك'],
    ['جاري أبو علي', '7,500', 'عليك'],
  ];
  people.forEach(([name, amount, side], i) => {
    const y = 566 + i * 154;
    box(ctx, P, y, SW - 2 * P, 136, 36, '#fff');
    avatar(ctx, R - 64, y + 68, name.slice(0, 1));
    text(ctx, name, R - 124, y + 80, { weight: 700, size: 32 });
    const color = side === 'لك' ? C.brand : C.danger;
    text(ctx, amount, P + 30, y + 70, { weight: 800, size: 38, color, align: 'left' });
    text(ctx, side, P + 30, y + 108, { size: 22, color: C.muted, align: 'left' });
  });
  fab(ctx, P + 10, 1360, 'إضافة');
}

// ---------- Receipts (800 × 440, the card's aspect ratio) ----------

type Receipt = {
  chip: string;
  tone: 'danger' | 'success' | 'gold' | 'brand';
  title: string;
  amount?: string;
  sub: string;
  date?: string;
  verified?: boolean;
};

const tones = {
  danger: [C.danger, C.dangerSoft],
  success: [C.success, C.soft],
  gold: ['#A8650F', C.goldSoft],
  brand: [C.brand, C.soft],
} as const;

function drawReceipt(ctx: Ctx, r: Receipt) {
  const W = 800;
  const H = 440;
  const RX = W - 48;
  box(ctx, 0, 0, W, H, 40, '#fff');
  const [fg, bg] = tones[r.tone];
  ctx.font = font(700, 28);
  const cw = ctx.measureText(r.chip).width + 48;
  box(ctx, RX - cw, 40, cw, 58, 29, bg);
  text(ctx, r.chip, RX - 24, 79, { weight: 700, size: 28, color: fg });
  if (r.date) text(ctx, r.date, 48, 79, { size: 26, color: C.muted, align: 'left' });

  text(ctx, r.title, RX, 168, { weight: 700, size: 36 });
  if (r.verified) {
    text(ctx, 'الرصيد الختامي', RX, 224, { size: 26, color: C.muted });
    money(ctx, '12,500', 'ر.ي', RX, 292, 58, C.ink);
    ctx.save();
    ctx.setLineDash([12, 10]);
    ctx.strokeStyle = C.line;
    ctx.lineWidth = 3;
    ctx.beginPath();
    ctx.moveTo(48, 328);
    ctx.lineTo(RX, 328);
    ctx.stroke();
    ctx.restore();
    text(ctx, 'رمز التحقق', RX, 392, { size: 26, color: C.muted });
    ctx.direction = 'ltr';
    text(ctx, '4F9A-21C7', 48, 394, { weight: 700, size: 34, color: C.brand, align: 'left' });
    ctx.direction = 'rtl';
    return;
  }
  if (r.amount) {
    money(ctx, r.amount, 'ر.ي', RX, 270, 76, fg);
    text(ctx, r.sub, RX, 350, { size: 28, color: C.muted });
  } else {
    text(ctx, r.sub, RX, 236, { size: 28, color: C.muted });
  }
}

const receipts: Record<SceneVariant, Receipt[]> = {
  merchant: [
    { chip: 'دين جديد', tone: 'danger', title: 'أحمد سالم', amount: '5,000', sub: 'كيس أرز 25 كجم وزيت 4 لتر', date: '18 ديسمبر' },
    { chip: 'دفعة مستلمة', tone: 'success', title: 'محل النور', amount: '3,000', sub: 'نقدًا، والرصيد بعدها 8,000', date: '17 ديسمبر' },
    { chip: 'كشف موثق', tone: 'brand', title: 'كشف حساب نوفمبر', sub: '', verified: true },
  ],
  customer: [
    { chip: 'إشعار جديد', tone: 'gold', title: 'بقالة الأمانة سجّلت دينًا', amount: '5,000', sub: 'كيس أرز 25 كجم', date: 'الآن' },
    { chip: 'اعتراض', tone: 'danger', title: 'اعتراضك قيد المراجعة', sub: 'الرصيد لا يتغير حتى يعالجه المحل', date: 'أمس' },
    { chip: 'كشف موثق', tone: 'brand', title: 'كشف حساب نوفمبر', sub: '', verified: true },
  ],
  personal: [
    { chip: 'لك', tone: 'brand', title: 'أخي محمد', amount: '20,000', sub: 'سلفة شهر ديسمبر', date: '12 ديسمبر' },
    { chip: 'عليك', tone: 'danger', title: 'جاري أبو علي', amount: '7,500', sub: 'يُرد آخر الشهر', date: '9 ديسمبر' },
    { chip: 'نسخة احتياطية', tone: 'success', title: 'نسخة مشفرة جاهزة', sub: 'محمية بكلمة مرور تختارها أنت' },
  ],
};

function drawSeal(ctx: Ctx) {
  const S = 512;
  const c = S / 2;
  const g = ctx.createRadialGradient(c - 60, c - 80, 20, c, c, c);
  g.addColorStop(0, '#FFD27A');
  g.addColorStop(0.55, C.gold);
  g.addColorStop(1, '#B26E14');
  ctx.fillStyle = g;
  ctx.beginPath();
  ctx.arc(c, c, c - 2, 0, Math.PI * 2);
  ctx.fill();
  ctx.strokeStyle = 'rgba(255,255,255,0.6)';
  ctx.lineWidth = 10;
  ctx.beginPath();
  ctx.arc(c, c, 214, 0, Math.PI * 2);
  ctx.stroke();
  ctx.lineWidth = 4;
  ctx.beginPath();
  ctx.arc(c, c, 184, 0, Math.PI * 2);
  ctx.stroke();
  ctx.fillStyle = 'rgba(255,255,255,0.55)';
  for (let i = 0; i < 36; i++) {
    const a = (i / 36) * Math.PI * 2;
    ctx.beginPath();
    ctx.arc(c + Math.cos(a) * 199, c + Math.sin(a) * 199, 4, 0, Math.PI * 2);
    ctx.fill();
  }
  ctx.strokeStyle = '#fff';
  ctx.lineWidth = 44;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  ctx.beginPath();
  ctx.moveTo(158, 262);
  ctx.lineTo(228, 330);
  ctx.lineTo(360, 192);
  ctx.stroke();
}

function drawShadow(ctx: Ctx, size: number) {
  const g = ctx.createRadialGradient(size / 2, size / 2, 0, size / 2, size / 2, size / 2);
  g.addColorStop(0, 'rgba(5,72,61,0.38)');
  g.addColorStop(0.5, 'rgba(5,72,61,0.14)');
  g.addColorStop(1, 'rgba(5,72,61,0)');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, size, size);
}

// ---------- Motion helpers ----------

const clamp01 = (x: number) => Math.min(1, Math.max(0, x));
const easeOutCubic = (x: number) => 1 - Math.pow(1 - x, 3);
const easeInCubic = (x: number) => x * x * x;
const easeOutBack = (x: number) => {
  const c1 = 1.5;
  const c3 = c1 + 1;
  return 1 + c3 * Math.pow(x - 1, 3) + c1 * Math.pow(x - 1, 2);
};
const lerp = (a: number, b: number, t: number) => a + (b - a) * t;

type Pose = { p: [number, number, number]; r: [number, number, number]; s: number };
type Actor = {
  obj: Object3D;
  from: Pose;
  to: Pose;
  start: number;
  dur: number;
  ease: (x: number) => number;
  float: number;
  phase: number;
};

function apply(a: Actor, t: number, time: number, still: boolean) {
  const k = still ? 1 : a.ease(clamp01((t - a.start) / a.dur));
  const settle = still ? 0 : clamp01((t - a.start - a.dur) / 1.2);
  const bob = Math.sin(time * 0.9 + a.phase) * a.float * settle;
  const sway = Math.sin(time * 0.6 + a.phase * 1.7) * a.float * 0.35 * settle;
  a.obj.position.set(
    lerp(a.from.p[0], a.to.p[0], k),
    lerp(a.from.p[1], a.to.p[1], k) + bob,
    lerp(a.from.p[2], a.to.p[2], k),
  );
  a.obj.rotation.set(
    lerp(a.from.r[0], a.to.r[0], k) + sway * 0.5,
    lerp(a.from.r[1], a.to.r[1], k) + sway,
    lerp(a.from.r[2], a.to.r[2], k),
  );
  a.obj.scale.setScalar(lerp(a.from.s, a.to.s, k));
  a.obj.visible = still || t >= a.start;
}

function loadImage(src: string) {
  return new Promise<HTMLImageElement | null>((resolve) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => resolve(null);
    img.src = src;
  });
}

// ---------- Mount ----------

export async function mountLedgerScene(
  host: HTMLElement,
  variant: SceneVariant,
  { reducedMotion }: { reducedMotion: boolean },
) {
  await Promise.all([400, 500, 700, 800].map((w) => document.fonts.load(font(w, 30))));
  const mark = variant === 'merchant' ? await loadImage('/favicon.png') : null;

  const renderer = new WebGLRenderer({ antialias: true, alpha: true, powerPreference: 'high-performance' });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
  renderer.outputColorSpace = SRGBColorSpace;
  renderer.toneMapping = ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;
  const maxAniso = renderer.capabilities.getMaxAnisotropy();

  const tex = (c: HTMLCanvasElement) => {
    const t = new CanvasTexture(c);
    t.colorSpace = SRGBColorSpace;
    t.anisotropy = maxAniso;
    return t;
  };

  const scene = new Scene();
  const pmrem = new PMREMGenerator(renderer);
  scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
  scene.add(new AmbientLight('#ffffff', 0.35));
  const key = new DirectionalLight('#ffffff', 1.3);
  key.position.set(-3, 5, 6);
  scene.add(key);

  const camera = new PerspectiveCamera(28, 1, 0.1, 100);
  const root = new Group();
  scene.add(root);

  // Shared pieces
  const shadowCanvas = canvas(256, 256);
  drawShadow(shadowCanvas.ctx, 256);
  const shadowMat = new MeshBasicMaterial({ map: tex(shadowCanvas.c), transparent: true, depthWrite: false });
  const paperMat = new MeshPhysicalMaterial({ color: '#ffffff', roughness: 0.5, clearcoat: 0.4, clearcoatRoughness: 0.4 });

  // Phone
  const phone = new Group();
  const body = new Mesh(
    new RoundedBoxGeometry(2.36, 4.84, 0.26, 8, 0.34),
    new MeshPhysicalMaterial({ color: C.ink, metalness: 0.55, roughness: 0.3, clearcoat: 1, clearcoatRoughness: 0.12 }),
  );
  const screenCanvas = canvas(SW, SH);
  if (variant === 'merchant') drawMerchant(screenCanvas.ctx, mark);
  else if (variant === 'customer') drawCustomer(screenCanvas.ctx);
  else drawPersonal(screenCanvas.ctx);
  const screen = new Mesh(
    new PlaneGeometry(2.16, 4.62),
    new MeshBasicMaterial({ map: tex(screenCanvas.c), transparent: true, toneMapped: false }),
  );
  screen.position.z = 0.131;
  const glare = canvas(256, 512);
  const gg = glare.ctx.createLinearGradient(0, 0, 256, 512);
  gg.addColorStop(0, 'rgba(255,255,255,0.22)');
  gg.addColorStop(0.35, 'rgba(255,255,255,0)');
  glare.ctx.fillStyle = gg;
  glare.ctx.fillRect(0, 0, 256, 512);
  const glass = new Mesh(
    new PlaneGeometry(2.16, 4.62),
    new MeshBasicMaterial({ map: tex(glare.c), transparent: true, depthWrite: false, toneMapped: false }),
  );
  glass.position.z = 0.133;
  const phoneShadow = new Mesh(new PlaneGeometry(4.4, 6.6), shadowMat);
  phoneShadow.position.set(0.25, -0.35, -0.45);
  phone.add(phoneShadow, body, screen, glass);
  root.add(phone);

  // Receipts
  const cards = receipts[variant].map((r) => {
    const g = new Group();
    const face = canvas(800, 440);
    drawReceipt(face.ctx, r);
    const slab = new Mesh(new RoundedBoxGeometry(2.0, 1.1, 0.05, 4, 0.1), paperMat);
    const front = new Mesh(
      new PlaneGeometry(2.0, 1.1),
      new MeshBasicMaterial({ map: tex(face.c), transparent: true, toneMapped: false }),
    );
    front.position.z = 0.027;
    const sh = new Mesh(new PlaneGeometry(2.9, 2.0), shadowMat);
    sh.position.set(0.08, -0.16, -0.16);
    g.add(sh, slab, front);
    root.add(g);
    return g;
  });

  // Seal, attached to the third receipt so it moves with it once stamped
  const sealCanvas = canvas(512, 512);
  drawSeal(sealCanvas.ctx);
  const sealGold = new MeshPhysicalMaterial({ color: C.gold, metalness: 0.85, roughness: 0.25, clearcoat: 0.6 });
  const coin = new Mesh(new CylinderGeometry(0.4, 0.4, 0.09, 64), sealGold);
  coin.rotation.x = Math.PI / 2;
  // The emblem is a separate face so it reads upright, not mapped on the cap.
  const emblem = new Mesh(
    new PlaneGeometry(0.8, 0.8),
    new MeshStandardMaterial({ map: tex(sealCanvas.c), transparent: true, metalness: 0.3, roughness: 0.35 }),
  );
  emblem.position.z = 0.047;
  const seal = new Group();
  seal.add(coin, emblem);
  const sealHolder = new Group();
  sealHolder.add(seal);
  cards[2].add(sealHolder);
  const ring = new Mesh(
    new RingGeometry(0.42, 0.47, 64),
    new MeshBasicMaterial({ color: C.gold, transparent: true, opacity: 0, depthWrite: false, toneMapped: false }),
  );
  ring.position.set(-0.78, 0.3, 0.04);
  cards[2].add(ring);

  // A few small orbs for depth
  const orbGeo = new SphereGeometry(1, 32, 32);
  const orbs = [
    { color: C.gold, s: 0.09, p: [2.3, 2.1, 0.2] },
    { color: C.brand, s: 0.13, p: [-2.4, -0.2, -0.6] },
    { color: C.soft, s: 0.07, p: [1.6, -2.2, 1.3] },
    { color: C.gold, s: 0.05, p: [-0.9, 2.5, 0.9] },
  ].map((o, i) => {
    const m = new Mesh(orbGeo, new MeshPhysicalMaterial({ color: o.color, roughness: 0.2, metalness: 0.3, clearcoat: 1 }));
    m.scale.setScalar(o.s);
    m.position.set(o.p[0], o.p[1], o.p[2]);
    root.add(m);
    return { m, base: o.p, phase: i * 1.3 };
  });

  const actors: Actor[] = [
    {
      obj: phone,
      from: { p: [0.35, -1.8, -1.2], r: [0.3, 0.95, 0], s: 0.92 },
      to: { p: [0.35, 0, 0], r: [0.02, 0.3, 0], s: 1 },
      start: 0,
      dur: 1.5,
      ease: easeOutCubic,
      float: 0.05,
      phase: 0,
    },
    ...[
      { p: [-1.8, 1.45, 0.5], r: [0.08, 0.42, -0.06] },
      { p: [2.1, 0.3, 0.95], r: [-0.04, 0.16, 0.07] },
      { p: [-1.45, -1.55, 1.1], r: [-0.06, 0.36, 0.04] },
    ].map(
      (to, i): Actor => ({
        obj: cards[i],
        from: { p: [0.35, 0, -0.3], r: [0, 0.3, 0], s: 0.2 },
        to: { p: to.p as Pose['p'], r: to.r as Pose['r'], s: 1 },
        start: 0.55 + i * 0.22,
        dur: 1.15,
        ease: easeOutBack,
        float: 0.07,
        phase: 1 + i * 1.9,
      }),
    ),
  ];

  const sealStart = 2.05;
  const sealLand = 2.5;
  const ringMat = ring.material as MeshBasicMaterial;

  // Fit the composition to the canvas
  const fit = () => {
    const w = host.clientWidth;
    const h = host.clientHeight;
    if (!w || !h) return;
    renderer.setSize(w, h, false);
    camera.aspect = w / h;
    const tan = Math.tan((camera.fov * Math.PI) / 360);
    const dist = Math.max(3.0 / tan, 3.6 / (tan * camera.aspect)) + 0.5;
    camera.position.set(0.15, 0, dist);
    camera.lookAt(0.15, 0, 0);
    camera.updateProjectionMatrix();
  };

  renderer.domElement.style.width = '100%';
  renderer.domElement.style.height = '100%';
  renderer.domElement.style.display = 'block';
  host.appendChild(renderer.domElement);
  fit();

  // Pointer parallax (fine pointers only) and scroll lift
  const pointer = { x: 0, y: 0 };
  const smooth = { x: 0, y: 0, scroll: 0 };
  if (!reducedMotion && matchMedia('(pointer: fine)').matches) {
    window.addEventListener(
      'pointermove',
      (e) => {
        pointer.x = (e.clientX / window.innerWidth) * 2 - 1;
        pointer.y = (e.clientY / window.innerHeight) * 2 - 1;
      },
      { passive: true },
    );
  }

  const t0 = performance.now();
  const frame = (now: number) => {
    const t = (now - t0) / 1000;
    const still = reducedMotion;
    for (const a of actors) apply(a, t, t, still);

    // Seal: drops in, stamps, and the receipt answers with a small bounce
    const sk = still ? 1 : clamp01((t - sealStart) / (sealLand - sealStart));
    sealHolder.visible = still || t >= sealStart;
    sealHolder.position.set(-0.78, 0.3, lerp(2.6, 0.075, easeInCubic(sk)));
    seal.rotation.z = still ? 0 : lerp(-2.6, 0, easeOutCubic(sk));
    const since = t - sealLand;
    const impulse = !still && since > 0 ? Math.exp(-since * 7) * Math.sin(since * 28) : 0;
    sealHolder.scale.setScalar(1 + impulse * 0.12);
    cards[2].position.z -= impulse * 0.12;
    if (!still && since > 0 && since < 0.9) {
      const rk = since / 0.9;
      ring.scale.setScalar(1 + easeOutCubic(rk) * 1.6);
      ringMat.opacity = 0.85 * (1 - rk);
    } else {
      ringMat.opacity = 0;
    }

    for (const o of orbs) {
      o.m.position.y = o.base[1] + (still ? 0 : Math.sin(t * 0.8 + o.phase) * 0.12);
    }

    smooth.x = lerp(smooth.x, pointer.x, 0.05);
    smooth.y = lerp(smooth.y, pointer.y, 0.05);
    const rect = host.getBoundingClientRect();
    const scroll = clamp01(-rect.top / Math.max(rect.height, 1));
    smooth.scroll = lerp(smooth.scroll, scroll, 0.12);
    root.rotation.y = smooth.x * 0.22;
    root.rotation.x = smooth.y * 0.12 + smooth.scroll * 0.25;
    root.position.y = smooth.scroll * 0.9;

    renderer.render(scene, camera);
  };

  // Render only while the scene is on screen
  let raf = 0;
  let visible = false;
  const loop = (now: number) => {
    frame(now);
    if (visible && !reducedMotion) raf = requestAnimationFrame(loop);
  };
  const io = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    cancelAnimationFrame(raf);
    if (visible) raf = requestAnimationFrame(loop);
  });
  io.observe(host);

  new ResizeObserver(() => {
    fit();
    if (reducedMotion) frame(performance.now());
  }).observe(host);

  renderer.domElement.addEventListener('webglcontextlost', () => {
    cancelAnimationFrame(raf);
    host.closest('.hero-3d')?.classList.remove('is-ready');
  });

  frame(performance.now());
  pmrem.dispose();
}
