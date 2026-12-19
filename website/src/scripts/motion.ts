// Site-wide motion. Everything here is an enhancement: content is visible
// without JavaScript, and nothing moves when the reader asks for reduced motion.

const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
const finePointer = matchMedia('(hover: hover) and (pointer: fine)').matches;

// 1. Reveal elements once as they enter the screen. Elements that arrive
//    together are staggered, ordered top to bottom and then right to left.
function setupReveals() {
  const targets = document.querySelectorAll<HTMLElement>('.reveal');
  if (reduce || !('IntersectionObserver' in window)) {
    targets.forEach((el) => el.classList.add('is-in'));
    return;
  }
  const io = new IntersectionObserver(
    (entries) => {
      const arriving = entries
        .filter((e) => e.isIntersecting)
        .map((e) => e.target as HTMLElement)
        .sort((a, b) => {
          const ra = a.getBoundingClientRect();
          const rb = b.getBoundingClientRect();
          return Math.abs(ra.top - rb.top) > 24 ? ra.top - rb.top : rb.right - ra.right;
        });
      arriving.forEach((el, i) => {
        el.style.setProperty('--d', `${Math.min(i, 6) * 90}ms`);
        el.classList.add('is-in');
        io.unobserve(el);
        countUp(el);
      });
    },
    { rootMargin: '0px 0px -8% 0px', threshold: 0.12 },
  );
  targets.forEach((el) => io.observe(el));
}

// 2. Numbers marked data-count rise from zero when their block is revealed.
function countUp(scope: HTMLElement) {
  const nodes = scope.matches('[data-count]')
    ? [scope]
    : Array.from(scope.querySelectorAll<HTMLElement>('[data-count]'));
  for (const node of nodes) {
    const target = Number(node.dataset.count);
    if (!Number.isFinite(target) || node.dataset.counted) continue;
    node.dataset.counted = '1';
    const start = performance.now();
    const duration = 1200;
    const step = (now: number) => {
      const k = Math.min(1, (now - start) / duration);
      const eased = 1 - Math.pow(1 - k, 3);
      node.textContent = Math.round(target * eased).toLocaleString('en-US');
      if (k < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
}

// 3. Cards follow the pointer: a soft light under the cursor, and a slight
//    tilt on cards marked data-tilt. Mouse and trackpad only.
function setupCards() {
  if (!finePointer) return;
  let active: HTMLElement | null = null;

  const reset = (card: HTMLElement) => {
    card.style.removeProperty('--rx');
    card.style.removeProperty('--ry');
  };

  document.addEventListener(
    'pointermove',
    (e) => {
      const card = (e.target as Element | null)?.closest?.<HTMLElement>('.card') ?? null;
      if (active && active !== card) reset(active);
      active = card;
      if (!card) return;
      const r = card.getBoundingClientRect();
      const x = e.clientX - r.left;
      const y = e.clientY - r.top;
      card.style.setProperty('--mx', `${x}px`);
      card.style.setProperty('--my', `${y}px`);
      if (!reduce && card.hasAttribute('data-tilt')) {
        card.style.setProperty('--rx', `${(0.5 - y / r.height) * 6}deg`);
        card.style.setProperty('--ry', `${(x / r.width - 0.5) * 8}deg`);
      }
    },
    { passive: true },
  );

  document.documentElement.addEventListener('pointerleave', () => {
    if (active) reset(active);
    active = null;
  });
}

// 4. The header gains a shadow once the page scrolls.
function setupHeader() {
  const header = document.querySelector<HTMLElement>('[data-site-header]');
  if (!header) return;
  const update = () => header.toggleAttribute('data-scrolled', window.scrollY > 8);
  update();
  window.addEventListener('scroll', update, { passive: true });
}

setupReveals();
setupCards();
setupHeader();
