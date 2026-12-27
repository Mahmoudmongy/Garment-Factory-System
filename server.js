'use strict';

/* سيرفر الإنتاج — بيخدم preview/ كملفات ثابتة ويولّد /config.js من متغيرات البيئة.
   عشان مفاتيح المشروع تتبدّل على Railway من غير أي rebuild أو تعديل في الكود. */

const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, 'preview');
const JS_DIR = path.join(ROOT, 'js');
const PORT = Number(process.env.PORT || 3000);

/* الشاشات الثقيلة والوحدات المساندة تُقدَّم منفصلة لتقليل تحميل أول فتح على الهاتف. */
const STANDALONE = new Set(['12-cut-orders.js', '24-workers.js', '25-accounts.js', '26-expenses.js', '27-supplies.js', '30-reports.js', '33-audit.js', '34-help.js', '35-my-work.js', '36-worker-pay.js', '40-paging.js', '37-settings.js']);
const appJs = () => {
  const files = fs.readdirSync(JS_DIR)
    .filter((f) => f.endsWith('.js') && !STANDALONE.has(f))
    .sort();
  if (!files.length) return null;
  return files.map((f) => fs.readFileSync(path.join(JS_DIR, f), 'utf8')).join('');
};

const { buildCsp, inlineScriptHashes } = require('./tools/csp');

const SUPABASE_URL = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
const SUPABASE_KEY = process.env.SUPABASE_PUBLISHABLE_KEY || process.env.SUPABASE_ANON_KEY || '';

if (!SUPABASE_URL || !SUPABASE_KEY) {
  console.error('FATAL: SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY must be set.');
  process.exit(1);
}

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.webmanifest': 'application/manifest+json; charset=utf-8',
};

/* كل مستند بيقدمه السيرفر بياخد نفس سياسة الأمان، وبصمات سكربتاته المضمّنة
   بتتحسب من الملف نفسه — فالملف يتعدّل، البصمة تتغيّر معاه. */
const CSP = buildCsp(SUPABASE_URL, ['index.html', 'pwa-diagnostics.html'].flatMap(
  (name) => inlineScriptHashes(fs.readFileSync(path.join(ROOT, name), 'utf8'))));

const configJs = () =>
  `window.OB_SUPABASE_URL=${JSON.stringify(SUPABASE_URL)};`
  + `window.OB_SUPABASE_KEY=${JSON.stringify(SUPABASE_KEY)};`;

const send = (res, status, body, type, extra) => {
  res.writeHead(status, Object.assign({
    'Content-Type': type,
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'Content-Security-Policy': CSP,
    'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
  }, extra || {}));
  res.end(body);
};

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  let pathname = decodeURIComponent(url.pathname);

  if (pathname === '/config.js') {
    return send(res, 200, configJs(), TYPES['.js'], { 'Cache-Control': 'no-store' });
  }

  if (pathname === '/healthz') {
    return send(res, 200, 'ok', 'text/plain; charset=utf-8');
  }

  if (pathname === '/app.js') {
    const body = appJs();
    if (!body) return send(res, 500, 'app modules missing', 'text/plain; charset=utf-8');
    return send(res, 200, body, TYPES['.js'], { 'Cache-Control': 'no-cache' });
  }

  if (pathname === '/') pathname = '/index.html';

  /* منع الخروج من مجلد preview */
  const filePath = path.join(ROOT, pathname);
  if (!filePath.startsWith(ROOT + path.sep)) {
    return send(res, 403, 'forbidden', 'text/plain; charset=utf-8');
  }

  fs.stat(filePath, (err, stat) => {
    if (err || !stat.isFile()) {
      return send(res, 404, 'not found', 'text/plain; charset=utf-8');
    }
    const ext = path.extname(filePath).toLowerCase();
    const type = TYPES[ext] || 'application/octet-stream';
    /* app.js/db.js/index.html لازم يتحدّثوا فورًا بعد أي نشر. */
    const cache = ext === '.html' || ext === '.js'
      ? 'no-cache'
      : 'public, max-age=3600';
    res.writeHead(200, {
      'Content-Type': type,
      'Content-Length': stat.size,
      'Cache-Control': cache,
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy': CSP,
      'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
    });
    fs.createReadStream(filePath).pipe(res);
  });
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`listening on :${PORT} — supabase ${SUPABASE_URL}`);
});
