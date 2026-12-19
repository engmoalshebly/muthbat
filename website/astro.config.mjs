// @ts-check
import { defineConfig } from 'astro/config';
import sitemap from '@astrojs/sitemap';
import tailwindcss from '@tailwindcss/vite';
import { legacyPages, syncLegacy } from './scripts/sync-legacy.mjs';

/**
 * Copies /privacy, /terms, /verify and /account-deletion from ../web into
 * public/ before every dev or build run, so ../web stays their only source.
 * @type {import('astro').AstroIntegration}
 */
const legacyIntegration = {
  name: 'muthbat-legacy-pages',
  hooks: {
    'astro:config:setup': ({ logger }) => {
      syncLegacy();
      logger.info(`copied ${legacyPages.join(', ')} from ../web`);
    },
  },
};

/**
 * In `astro dev`, files in public/ are served as-is, so /privacy/ would not
 * resolve to public/privacy/index.html the way a static host does. This
 * rewrite only runs in the dev server; the build output needs nothing.
 * @type {import('vite').Plugin}
 */
const serveLegacyIndexes = {
  name: 'serve-legacy-indexes',
  configureServer(server) {
    server.middlewares.use((req, _res, next) => {
      const path = (req.url ?? '').split('?')[0];
      const page = legacyPages.find((p) => path === `/${p}` || path === `/${p}/`);
      if (page) req.url = `/${page}/index.html`;
      next();
    });
  },
};

// The production domain. Change it here if the site moves.
export default defineConfig({
  site: 'https://muthbat.app',
  trailingSlash: 'ignore',
  build: { format: 'directory' },
  integrations: [
    legacyIntegration,
    sitemap({
      // The legacy pages are static files, not Astro routes; list them too.
      customPages: legacyPages.map((p) => `https://muthbat.app/${p}/`),
    }),
  ],
  vite: {
    plugins: [tailwindcss(), serveLegacyIndexes],
    // three.js (~140 kB gzipped) is its own chunk, loaded only when a 3D
    // hero is about to scroll into view, so its size is expected.
    build: { chunkSizeWarningLimit: 700 },
  },
});
