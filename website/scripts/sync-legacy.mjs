// Copies the pages that already live in ../web into public/, so they keep
// their URLs (/privacy, /terms, /verify, /account-deletion) in the new site.
// Their links are registered in Google Play and printed on statements, so
// the URLs must not change. ../web remains the only place to edit them.
//
// astro.config.mjs runs this before every `astro dev` and `astro build`.
// It can also be run alone: node scripts/sync-legacy.mjs
import { cpSync, existsSync, rmSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const legacyPages = ['privacy', 'terms', 'verify', 'account-deletion'];

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const source = join(root, '..', 'web');

export function syncLegacy() {
  for (const page of legacyPages) {
    const from = join(source, page);
    const to = join(root, 'public', page);
    if (!existsSync(from)) throw new Error(`sync-legacy: missing ${from}`);
    rmSync(to, { recursive: true, force: true });
    // Tests and notes stay in ../web; they are not part of the published site.
    cpSync(from, to, {
      recursive: true,
      filter: (path) => !path.endsWith('_test.js') && !path.endsWith('README.md'),
    });
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  syncLegacy();
  console.log(`sync-legacy: copied ${legacyPages.join(', ')}`);
}
