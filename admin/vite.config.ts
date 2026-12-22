import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';
import { targets, type TargetName } from './src/targets.ts';

// The panel has no Node type package; this is all it needs from it.
declare const process: { env: Record<string, string | undefined> };

const name = process.env.ADMIN_TARGET || 'staging';
if (!Object.hasOwn(targets, name)) throw new Error(`Unknown ADMIN_TARGET: ${name}`);
const target = targets[name as TargetName];

// The published page may only run its own files and talk to one project. The
// dev server needs inline scripts for hot reload, so this is for builds.
const contentSecurityPolicy: Plugin = {
  name: 'content-security-policy',
  apply: 'build',
  transformIndexHtml: () => [
    {
      tag: 'meta',
      attrs: {
        'http-equiv': 'Content-Security-Policy',
        content: [
          "default-src 'none'",
          "script-src 'self'",
          "style-src 'self'",
          "font-src 'self'",
          "img-src 'self' data:",
          `connect-src ${target.supabaseUrl}`,
          "base-uri 'none'",
          "form-action 'none'",
        ].join('; '),
      },
      injectTo: 'head-prepend',
    },
  ],
};

export default defineConfig({
  define: { __ADMIN_TARGET__: JSON.stringify(name) },
  plugins: [react(), contentSecurityPolicy],
  // Only this computer can open the local panel.
  server: { host: '127.0.0.1', port: 4330, strictPort: true },
  preview: { host: '127.0.0.1', port: 4331, strictPort: true },
  // Kept apart, so a staging build is never served as production.
  build: { assetsInlineLimit: 0, outDir: name === 'production' ? 'dist-production' : 'dist' },
});
