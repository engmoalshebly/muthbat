import { flushSync } from 'react-dom';

export const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

/** Applies a change of view, animated where the browser can. Resolves when it is over. */
export async function changeView(update: () => void): Promise<void> {
  if (!document.startViewTransition || reducedMotion()) return flushSync(update);
  const transition = document.startViewTransition(() => flushSync(update));
  // A skipped animation (a hidden tab, a second click) still applies the change.
  transition.ready.catch(() => undefined);
  await transition.finished.catch(() => undefined);
}
