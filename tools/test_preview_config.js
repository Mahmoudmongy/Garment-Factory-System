'use strict';

const assert = require('node:assert/strict');
const {
  PRODUCTION_PROJECT_REF,
  PRODUCTION_SUPABASE_URL,
  buildSupabaseConfig,
} = require('./preview_config');

const empty = 'window.OB_SUPABASE_URL = "";\nwindow.OB_SUPABASE_KEY = "";\n';
assert.equal(buildSupabaseConfig({ target: 'preview' }), empty,
  'a local disconnected Preview build may remain static-only');

const productionKey = 'sb_publishable_production';
const expected = 'window.OB_SUPABASE_URL = "' + PRODUCTION_SUPABASE_URL + '";\n'
  + 'window.OB_SUPABASE_KEY = "' + productionKey + '";\n';
assert.equal(
  buildSupabaseConfig({ target: 'preview', url: PRODUCTION_SUPABASE_URL, key: productionKey }),
  expected,
  'Cloudflare Preview accepts the exact Production project with a publishable key'
);
assert.equal(
  buildSupabaseConfig({ target: 'production', url: PRODUCTION_SUPABASE_URL, key: productionKey }),
  expected,
  'Production accepts only its fixed project and publishable key'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: 'https://abcdefghijklmnopqrst.supabase.co', key: productionKey }),
  /must target the Garment Factory Production/,
  'Cloudflare Preview rejects Testing or any other Supabase project'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: PRODUCTION_SUPABASE_URL }),
  /requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY/,
  'Cloudflare Preview rejects an incomplete Production configuration'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'production', url: 'https://abcdefghijklmnopqrst.supabase.co', key: productionKey }),
  /must target the Garment Factory Production/,
  'Production cannot be pointed at Testing or another project'
);
const serviceRoleJwt = 'header.' + Buffer.from(JSON.stringify({ role: 'service_role' })).toString('base64url') + '.signature';
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: PRODUCTION_SUPABASE_URL, key: serviceRoleJwt }),
  /service_role/,
  'Service Role keys are rejected before they can be bundled'
);
assert.equal(PRODUCTION_PROJECT_REF, 'xfttxitgwqvqztssbxra');

console.log('Preview Supabase tests passed — local disconnected build, Production-only Cloudflare targets, and no service_role.');
