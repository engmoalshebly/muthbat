import { targets, type TargetName } from './targets';

// Chosen when the panel is started or built, never on the page: see
// vite.config.ts. Staging unless ADMIN_TARGET=production.
declare const __ADMIN_TARGET__: TargetName;

export const target = targets[__ADMIN_TARGET__];
