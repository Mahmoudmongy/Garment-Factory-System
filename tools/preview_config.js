'use strict';

const PRODUCTION_PROJECT_REF = 'xfttxitgwqvqztssbxra';
const PRODUCTION_SUPABASE_URL = 'https://' + PRODUCTION_PROJECT_REF + '.supabase.co';
const PROJECT_REF_PATTERN = /^[a-z0-9]{20}$/;

function isServiceRoleKey(key) {
  if (!key) return false;
  if (/service[_-]?role/i.test(key) || key.startsWith('sb_secret_')) return true;
  const parts = key.split('.');
  if (parts.length !== 3) return false;
  try {
    const payload = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
    return payload.role === 'service_role';
  } catch (_) {
    return false;
  }
}

function renderConfig(url, key) {
  return 'window.OB_SUPABASE_URL = ' + JSON.stringify(url) + ';\n'
    + 'window.OB_SUPABASE_KEY = ' + JSON.stringify(key) + ';\n';
}

function buildSupabaseConfig(options = {}) {
  const target = String(options.target || 'preview');
  const url = String(options.url || '').trim().replace(/\/+$/, '');
  const key = String(options.key || '').trim();
  const testProjectRef = String(options.testProjectRef || '').trim();

  if (target !== 'preview' && target !== 'production') {
    throw new Error('BUILD_TARGET must be preview or production');
  }
  if (isServiceRoleKey(key)) {
    throw new Error('A service_role/secret key must never be shipped to a Worker');
  }

  if (target === 'preview') {
    if (!url && !key && !testProjectRef) return renderConfig('', '');
    if (!url || !key || !testProjectRef) {
      throw new Error('Preview requires SUPABASE_TEST_PROJECT_REF and SUPABASE_TEST_PUBLISHABLE_KEY together');
    }
    if (!PROJECT_REF_PATTERN.test(testProjectRef)) {
      throw new Error('SUPABASE_TEST_PROJECT_REF must be a 20-character Supabase project ref');
    }
    if (testProjectRef === PRODUCTION_PROJECT_REF || url === PRODUCTION_SUPABASE_URL) {
      throw new Error('Preview must never use the Production Supabase project');
    }
    const expectedUrl = 'https://' + testProjectRef + '.supabase.co';
    if (url !== expectedUrl) {
      throw new Error('Preview Supabase URL does not match SUPABASE_TEST_PROJECT_REF');
    }
    return renderConfig(url, key);
  }

  if (!url || !key) {
    throw new Error('Production build requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY');
  }
  if (url !== PRODUCTION_SUPABASE_URL) {
    throw new Error('Production build must target the Garment Factory Production project ref');
  }
  return renderConfig(url, key);
}

module.exports = {
  PRODUCTION_PROJECT_REF,
  PRODUCTION_SUPABASE_URL,
  buildSupabaseConfig,
  isServiceRoleKey,
};
