import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';
import { target } from './src/config.ts';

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
  plugins: [react(), contentSecurityPolicy],
  // Only this computer can open the local panel.
  server: { host: '127.0.0.1', port: 4330, strictPort: true },
  preview: { host: '127.0.0.1', port: 4331, strictPort: true },
  build: { assetsInlineLimit: 0 },
});
