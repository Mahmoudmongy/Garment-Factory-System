#!/usr/bin/env node
/* يجهّز نسخة النشر الثابتة: preview/ → dist/.

   Cloudflare Pages بيشغّل `npm run build` تلقائياً لما يلاقي package.json،
   وبيتوقع مجلد ناتج اسمه dist. المشروع ملهوش خطوة بناء حقيقية، فالسكربت ده
   مجرد نسخ — وجوده بيخلّي الإعدادات الافتراضية تنشر من غير أي ضبط يدوي. */

const fs = require('fs');
const path = require('path');
const { buildSupabaseConfig } = require('./preview_config');
const { buildCsp, inlineScriptHashes } = require('./csp');

const root = path.resolve(__dirname, '..');
const src = path.join(root, 'preview');
const out = path.join(root, 'dist');

/* ملفات مساعدة للتطوير المحلي، مالها لازمة في النشر. */
const SKIP = new Set(['serve.js', '.DS_Store', 'Thumbs.db']);

if (!fs.existsSync(src)) {
  console.error('preview/ مش موجود — مفيش حاجة تتنسخ');
  process.exit(1);
}

fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });

let count = 0;
for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
  if (SKIP.has(entry.name)) continue;
  fs.cpSync(path.join(src, entry.name), path.join(out, entry.name), {
    recursive: true,
    filter: (from) => !SKIP.has(path.basename(from)),
  });
  count += 1;
}

/* لا تُنسخ إعدادات الاتصال من ملفات المصدر. كل Cloudflare Preview
   يُبنى بمشروع Production عبر Publishable Key من GitHub Actions. */
const supabaseConfig = buildSupabaseConfig({
  target: process.env.BUILD_TARGET || 'preview',
  url: process.env.SUPABASE_URL || '',
  key: process.env.SUPABASE_PUBLISHABLE_KEY || '',
});
fs.writeFileSync(path.join(out, 'config.js'), supabaseConfig);

/* التقارير والمساعدة والترقيم وأوامر القص وحدات مستقلة؛ باقي الشاشات
   تُلصق في app.js. */
const STANDALONE = new Set(['30-reports.js', '33-audit.js', '34-help.js', '40-paging.js', '12-cut-orders.js', '24-workers.js', '25-accounts.js', '26-expenses.js', '27-supplies.js', '35-my-work.js', '36-worker-pay.js', '37-settings.js']);
const jsDir = path.join(out, 'js');
if (!fs.existsSync(jsDir)) {
  console.error('preview/js/ مش موجود — الواجهة مفيهاش موديولات');
  process.exit(1);
}
const modules = fs.readdirSync(jsDir)
  .filter((f) => f.endsWith('.js') && !STANDALONE.has(f))
  .sort();
if (!modules.length) {
  console.error('preview/js/ فاضي');
  process.exit(1);
}
fs.writeFileSync(
  path.join(out, 'app.js'),
  modules.map((f) => fs.readFileSync(path.join(jsDir, f), 'utf8')).join(''),
);

/* VERSION في sw.js لازم يتغيّر مع كل نشر، وإلا الـ service worker بيفضل
   يقدّم النسخة القديمة من app.js/db.js للمستخدمين للأبد. حد كان لازم يفتكر
   يرفعه يدوياً، وده بيتنسى. بنحسبه من محتوى الملفات نفسها. */
const crypto = require('crypto');

/* Version each immutable shell asset from its actual bytes. The HTML is
   revalidated, while browsers can keep the versioned JS/CSS in their cache. */
const versionedAssets = [
  ['/config.js', path.join(out, 'config.js')],
  ['/manifest.json', path.join(out, 'manifest.json')],
  ['/icons/app-192.png', path.join(out, 'icons/app-192.png')],
  ['/icons/app-512.png', path.join(out, 'icons/app-512.png')],
  ['/db.js', path.join(out, 'db.js')],
  ['/app.js', path.join(out, 'app.js')],
  ['/js/12-cut-orders.js', path.join(out, 'js/12-cut-orders.js')],
  ['/js/24-workers.js', path.join(out, 'js/24-workers.js')],
  ['/js/25-accounts.js', path.join(out, 'js/25-accounts.js')],
  ['/js/26-expenses.js', path.join(out, 'js/26-expenses.js')],
  ['/js/27-supplies.js', path.join(out, 'js/27-supplies.js')],
  ['/js/30-reports.js', path.join(out, 'js/30-reports.js')],
  ['/js/33-audit.js', path.join(out, 'js/33-audit.js')],
  ['/js/34-help.js', path.join(out, 'js/34-help.js')],
  ['/js/35-my-work.js', path.join(out, 'js/35-my-work.js')],
  ['/js/36-worker-pay.js', path.join(out, 'js/36-worker-pay.js')],
  ['/js/37-settings.js', path.join(out, 'js/37-settings.js')],
  ['/js/40-paging.js', path.join(out, 'js/40-paging.js')],
  ['/interaction-tables.css', path.join(out, 'interaction-tables.css')],
  ['/workflow.css', path.join(out, 'workflow.css')],
];
let html = fs.readFileSync(path.join(out, 'index.html'), 'utf8');
for (const [url, file] of versionedAssets) {
  const version = crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex').slice(0, 12);
  const escaped = url.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  html = html.replace(new RegExp("(" + escaped + ")(?:\\?v=[^\"'\\s>]*)?", "g"), "$1?v=" + version);
}
fs.writeFileSync(path.join(out, 'index.html'), html);

/* سياسة أمان المحتوى بتتحسب على الملفات اللي هتتنشر فعلًا: بصمات السكربتات
   المضمّنة بعد ما أرقام النسخ اتغيّرت، ونطاق Supabase اللي هيتبعت للمتصفح.
   الهيدرز دي بيقراها الـ Worker من _headers وقت الخدمة. */
const headersPath = path.join(out, '_headers');
const htmlDocs = fs.readdirSync(out).filter((f) => f.endsWith('.html'));
const csp = buildCsp(
  process.env.SUPABASE_URL || '',
  htmlDocs.flatMap((name) => inlineScriptHashes(fs.readFileSync(path.join(out, name), 'utf8'))),
);
const headers = fs.readFileSync(headersPath, 'utf8');
const blockStart = headers.indexOf('/*\n');
if (blockStart < 0) {
  console.error('_headers: مش لاقي بلوك /* الافتراضي — مكانش هيتحطّ فيه CSP');
  process.exit(1);
}
const insertAt = blockStart + 3;
fs.writeFileSync(headersPath, headers.slice(0, insertAt)
  + `  Content-Security-Policy: ${csp}\n`
  + '  Strict-Transport-Security: max-age=31536000; includeSubDomains\n'
  + headers.slice(insertAt));

/* بصمة إصدار الـSW من ملفات الشل المتخزنة مسبقًا بس — الوحدات الكسولة
   والأيقونة الكبيرة بتتحدّث من الشبكة أولًا (runtime) فمش محتاجة تقلب
   إصدار الكاش وتعيد تنزيل الشل كله مع كل تعديل عليها. */
const shellFiles = ['index.html', 'app.js', 'db.js', 'config.js', 'manifest.json', 'icons/app-192.png', 'js/12-cut-orders.js', 'js/30-reports.js', 'js/34-help.js', 'js/40-paging.js', 'interaction-tables.css', 'workflow.css'];
const hash = crypto.createHash('sha256');
for (const name of shellFiles) {
  hash.update(fs.readFileSync(path.join(out, name)));
}
const version = 'v' + hash.digest('hex').slice(0, 12);

const swPath = path.join(out, 'sw.js');
const sw = fs.readFileSync(swPath, 'utf8');
if (!/^const VERSION = '[^']*';$/m.test(sw)) {
  console.error('sw.js: مش لاقي سطر const VERSION — مش هعرف أرقّيه');
  process.exit(1);
}
fs.writeFileSync(swPath, sw.replace(/^const VERSION = '[^']*';$/m, `const VERSION = '${version}';`));

/* لو الملفات دي ضاعت، النشر بيبان أخضر وهو مكسور. */
for (const required of ['index.html', 'app.js', 'db.js', 'config.js', 'manifest.json', 'sw.js', 'interaction-tables.css', 'workflow.css', 'icons/app-192.png', 'icons/app-512.png']) {
  if (!fs.existsSync(path.join(out, required))) {
    console.error(`ملف ناقص في النسخة الناتجة: ${required}`);
    process.exit(1);
  }
}

console.log(`dist/ جاهز — ${count} مدخل`);
