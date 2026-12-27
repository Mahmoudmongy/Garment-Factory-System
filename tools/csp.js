'use strict';

/* سياسة أمان المحتوى في مكان واحد. الـ Worker الثابت (Cloudflare) بيقراها من
   dist/_headers، وسيرفر Railway بيبعتها في الهيدر — الاتنين لازم يقولو نفس الكلام،
   وإلا واحد منهم يفتح الباب اللي التاني قافله.

   script-src مافيهاش 'unsafe-inline': السكربتات المضمّنة في الصفحات بتتسمح ببصمة
   sha256 بتتحسب من نص السكربت نفسه وقت البناء/التشغيل، وأي سطر inline جديد من غير
   بصمة بيوقف في المتصفح — والفحص tools/check_csp.py بيمنع ده قبل النشر. */

const crypto = require('crypto');

/* بصمات السكربتات المضمّنة في مستند HTML — سكربت واحد = بصمة واحدة. */
function inlineScriptHashes(html) {
  const hashes = [];
  const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi;
  let match = re.exec(html);
  while (match) {
    const digest = crypto.createHash('sha256').update(match[1], 'utf8').digest('base64');
    hashes.push(`'sha256-${digest}'`);
    match = re.exec(html);
  }
  return hashes;
}

function buildCsp(supabaseUrl, hashes) {
  const origin = String(supabaseUrl || '').replace(/\/+$/, '');
  const realtime = origin.replace(/^https:/, 'wss:');
  const connect = ["'self'"].concat(origin ? [origin, realtime] : []).join(' ');
  const img = ["'self'", 'data:', 'blob:'].concat(origin ? [origin] : []).join(' ');
  const script = ["'self'"].concat(hashes || []).join(' ');
  return [
    "default-src 'self'",
    `script-src ${script}`,
    /* الأنماط بتتحقن كـ style="..." في كل شاشة، فالسماح بالمضمّن هنا مقصود. */
    "style-src 'self' 'unsafe-inline'",
    `img-src ${img}`,
    `connect-src ${connect}`,
    "font-src 'self' data:",
    /* إطار الطباعة المضمّن (printDocInline) بيتكتب فيه مباشرة. */
    "frame-src 'self' blob:",
    "worker-src 'self'",
    "manifest-src 'self'",
    "object-src 'none'",
    "base-uri 'none'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join('; ');
}

module.exports = { buildCsp, inlineScriptHashes };
