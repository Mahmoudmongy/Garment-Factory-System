'use strict';

const PRODUCTION_PROJECT_REF = 'xfttxitgwqvqztssbxra';
const PRODUCTION_SUPABASE_URL = 'https://' + PRODUCTION_PROJECT_REF + '.supabase.co';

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

  if (target !== 'preview' && target !== 'production') {
    throw new Error('BUILD_TARGET must be preview or production');
  }
  if (isServiceRoleKey(key)) {
    throw new Error('A service_role/secret key must never be shipped to a Worker');
  }

  // Local static builds may remain disconnected. Cloudflare workflows require
  // the Production URL and publishable key before any Worker deployment.
  if (target === 'preview' && !url && !key) return renderConfig('', '');
  if (!url || !key) {
    throw new Error(target === 'preview'
      ? 'Cloudflare Preview requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY for the Production project'
      : 'Production build requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY');
  }
  if (url !== PRODUCTION_SUPABASE_URL) {
    throw new Error(target + ' build must target the Garment Factory Production project ref');
  }
  return renderConfig(url, key);
}

module.exports = {
  PRODUCTION_PROJECT_REF,
  PRODUCTION_SUPABASE_URL,
  buildSupabaseConfig,
  isServiceRoleKey,
};
