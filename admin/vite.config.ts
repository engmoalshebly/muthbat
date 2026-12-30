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
          `connect-src 'self' ${target.supabaseUrl}`,
          "base-uri 'none'",
          "form-action 'none'",
        ].join('; '),
      },
      injectTo: 'head-prepend',
    },
  ],
};

// The recovery functions answer browsers on the public site only. The local
// server passes on these two calls, so no server setting has to change. Each
// project has its own path: a production build is previewed without
// ADMIN_TARGET, and must still reach production.
const proxy = Object.fromEntries(
  Object.entries(targets).map(([project, { supabaseUrl }]) => [
    `^/fn/${project}/(send|verify)-whatsapp-otp$`,
    {
      target: supabaseUrl,
      changeOrigin: true,
      rewrite: (path: string) => path.replace(`/fn/${project}/`, '/functions/v1/'),
    },
  ]),
);

export default defineConfig({
  define: { __ADMIN_TARGET__: JSON.stringify(name) },
  plugins: [react(), contentSecurityPolicy],
  // Only this computer can open the local panel.
  server: { host: '127.0.0.1', port: 4330, strictPort: true, proxy },
  preview: { host: '127.0.0.1', port: 4331, strictPort: true, proxy },
  // Kept apart, so a staging build is never served as production.
  build: { assetsInlineLimit: 0, outDir: name === 'production' ? 'dist-production' : 'dist' },
});
