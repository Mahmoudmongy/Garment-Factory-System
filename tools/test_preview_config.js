'use strict';

const assert = require('node:assert/strict');
const {
  PRODUCTION_PROJECT_REF,
  PRODUCTION_SUPABASE_URL,
  buildSupabaseConfig,
} = require('./preview_config');

const empty = 'window.OB_SUPABASE_URL = "";\\nwindow.OB_SUPABASE_KEY = "";\\n';
assert.equal(buildSupabaseConfig({ target: 'preview' }), empty,
  'an unconfigured Preview must fail closed with no database URL or key');

const testRef = 'abcdefghijklmnopqrst';
const testUrl = 'https://' + testRef + '.supabase.co';
const testKey = 'sb_publishable_testing';
assert.equal(
  buildSupabaseConfig({ target: 'preview', url: testUrl, key: testKey, testProjectRef: testRef }),
  'window.OB_SUPABASE_URL = "' + testUrl + '";\\nwindow.OB_SUPABASE_KEY = "' + testKey + '";\\n',
  'Preview accepts only the explicitly configured Testing project'
);

assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: PRODUCTION_SUPABASE_URL, key: testKey, testProjectRef: PRODUCTION_PROJECT_REF }),
  /must never use the Production/,
  'Preview rejects the Production project'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: testUrl, key: testKey }),
  /requires SUPABASE_TEST_PROJECT_REF/,
  'Preview rejects incomplete Testing configuration'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: 'https://anotherref.supabase.co', key: testKey, testProjectRef: testRef }),
  /does not match SUPABASE_TEST_PROJECT_REF/,
  'Preview rejects a URL/ref mismatch'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'production', url: PRODUCTION_SUPABASE_URL }),
  /requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY/,
  'Production refuses to build without its explicit publishable key'
);
assert.throws(
  () => buildSupabaseConfig({ target: 'production', url: testUrl, key: testKey }),
  /must target the Garment Factory Production/,
  'Production cannot be pointed at Testing or another project'
);
const serviceRoleJwt = 'header.' + Buffer.from(JSON.stringify({ role: 'service_role' })).toString('base64url') + '.signature';
assert.throws(
  () => buildSupabaseConfig({ target: 'preview', url: testUrl, key: serviceRoleJwt, testProjectRef: testRef }),
  /service_role/,
  'Service Role keys are rejected before they can be bundled'
);

console.log('Preview Supabase isolation tests passed — blank fail-closed, Testing-only, Production-only, and no service_role.');
