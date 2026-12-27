/* ============================================================================
   الباركود — Code128B بحساب التحقق، مرسوم SVG
   ========================================================================== */
const C128 = ('212222,222122,222221,121223,121322,131222,122213,122312,132212,221213,' +
  '221312,231212,112232,122132,122231,113222,123122,123221,223211,221132,' +
  '221231,213212,223112,312131,311222,321122,321221,312212,322112,322211,' +
  '212123,212321,232121,111323,131123,131321,112313,132113,132311,211313,' +
  '231113,231311,112133,112331,132131,113123,113321,133121,313121,211331,' +
  '231131,213113,213311,213131,311123,311321,331121,312113,312311,332111,' +
  '314111,221411,431111,111224,111422,121124,121421,141122,141221,112214,' +
  '112412,122114,122411,142112,142211,241211,221114,413111,241112,134111,' +
  '111242,121142,121241,114212,124112,124211,411212,421112,421211,212141,' +
  '214121,412121,111143,111341,131141,114113,114311,411113,411311,113141,' +
  '114131,311141,411131,211412,211214,211232,2331112').split(',');

/* يرجّع مصفوفة أطوال: بار، فراغ، بار، فراغ… */
function code128B(text) {
  const codes = [104];
  for (const ch of String(text)) {
    const c = ch.charCodeAt(0);
    if (c < 32 || c > 126) continue;
    codes.push(c - 32);
  }
  let sum = 104;
  codes.forEach((c, i) => { if (i > 0) sum += c * i; });
  codes.push(sum % 103);
  codes.push(106);

  const widths = [];
  codes.forEach((c) => {
    for (const d of C128[c]) widths.push(Number(d));
  });
  return widths;
}

/* باركود SVG. العرض بيتحسب من عدد الوحدات عشان يفضل مقروء. */
function barcodeSVG(text, opts) {
  const o = Object.assign({ height: 46, unit: 1.7, quiet: 10 }, opts || {});
  const widths = code128B(text);
  const totalUnits = widths.reduce((a, b) => a + b, 0);
  const w = totalUnits * o.unit + o.quiet * 2;
  let x = o.quiet;
  let bars = '';
  widths.forEach((wid, i) => {
    const px = wid * o.unit;
    if (i % 2 === 0) bars += `<rect x="${x.toFixed(2)}" y="0" width="${px.toFixed(2)}" height="${o.height}" fill="#000"/>`;
    x += px;
  });
  return `<svg class="barcode" width="${w.toFixed(0)}" height="${o.height}" viewBox="0 0 ${w.toFixed(0)} ${o.height}"
    xmlns="http://www.w3.org/2000/svg" role="img" aria-label="باركود ${esc(text)}">
    <rect width="100%" height="100%" fill="#fff"/>${bars}</svg>`;
}

/* ============================================================================
   PDF — بنطبع مستند في نافذة مستقلة، والمتصفح بيحوّله PDF بحفظ الصفحة
   ========================================================================== */
function printDoc(title, bodyHtml, opts) {
  const o = Object.assign({ back: '#faf8f4' }, opts || {});
  const w = window.open('', '_blank');
  if (!w) { notifyErr('المتصفح منع فتح النافذة — اسمح بالنوافذ المنبثقة عشان تطبع'); return; }
  w.document.write(`<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
  <title>${esc(title)}</title>
  <style>
    @page{size:A4;margin:14mm}
    *{box-sizing:border-box}
    body{margin:0;font-family:"Times New Roman",Times,serif;color:#1c2430;background:#fff;
      font-size:13px;line-height:1.55}
    .sheet{max-width:190mm;margin:0 auto;padding:6mm 0}
    header.doc{display:flex;justify-content:space-between;align-items:flex-start;
      border-bottom:2px solid #0f5c50;padding-bottom:10px;margin-bottom:14px}
    .doc-brand{display:flex;gap:10px;align-items:center}
    .doc-logo{width:40px;height:40px;border-radius:8px;background:#0f5c50;overflow:hidden;color:#fff;
      display:grid;place-items:center;font-weight:700;font-size:18px}
    .doc-name{font-size:18px;font-weight:700}
    .doc-meta{font-size:11px;color:#4a5566}
    h1.doc-title{font-size:19px;margin:0 0 2px}
    .doc-code{font-size:12px;color:#4a5566}
    .party{display:flex;gap:24px;flex-wrap:wrap;margin:14px 0}
    .party div{font-size:12px}
    .party b{display:block;font-size:11px;color:#636c7d;font-weight:700;margin-bottom:2px}
    table{width:100%;border-collapse:collapse;margin-top:8px;font-size:12px}
    th,td{border:1px solid var(--line-strong);padding:6px 8px;text-align:start}
    th{background:${o.back};font-size:11px}
    td.num,th.th-num{text-align:left;font-variant-numeric:tabular-nums}
    td.num{direction:ltr;unicode-bidi:isolate;white-space:nowrap}
    tfoot td{font-weight:700;background:${o.back}}
    .totals{margin-top:10px;margin-inline-start:auto;width:62%}
    .totals tr td{border:none;padding:3px 8px}
    .totals tr td:last-child{text-align:end;font-variant-numeric:tabular-nums}
    .totals tr.grand td{border-top:1.5px solid #1c2430;font-size:14px;font-weight:700;padding-top:6px}
    .sign{display:flex;justify-content:space-between;margin-top:34px;font-size:12px}
    .sign div{width:42%;border-top:1px dashed var(--dash);padding-top:6px;text-align:center;color:var(--ink-soft)}
    .foot{margin-top:22px;font-size:10px;color:#636c7d;text-align:center;border-top:1px solid #e3ded3;padding-top:8px}
    .bar-area{text-align:center;margin-top:14px}
    .bar-area svg{max-width:100%}
    @media print{ .noprint{display:none!important} }
    .toolbar{position:fixed;top:10px;inset-inline-start:10px;display:flex;gap:8px;z-index:9}
    .toolbar button{font-family:inherit;font-size:13px;font-weight:700;padding:8px 14px;
      border-radius:8px;border:1px solid #0f5c50;background:#0f5c50;color:#fff;cursor:pointer}
    .toolbar button.alt{background:#fff;color:#0f5c50}
  </style></head><body>
  <div class="toolbar noprint">
    <button type="button" id="docPrint">طباعة / حفظ PDF</button>
    <button type="button" class="alt" id="docClose">إغلاق</button>
  </div>
  <div class="sheet">${bodyHtml}</div>
  </body></html>`);
  w.document.close();
  /* المستمعين بيتحطّوا من بره المستند: CSP بيمنع onclick المضمّن. */
  const printBtn = w.document.getElementById('docPrint');
  const closeBtn = w.document.getElementById('docClose');
  if (printBtn) printBtn.onclick = () => w.print();
  if (closeBtn) closeBtn.onclick = () => w.close();
  w.focus();
}

/* طباعة الباركود داخل إطار مخفي في نفس الشاشة؛ لا تفتح تبويبًا أو صفحة مستقلة. */
function printDocInline(title, bodyHtml, opts) {
  const frame = document.createElement('iframe');
  frame.title = title;
  frame.setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;pointer-events:none;border:0;z-index:-1';
  document.body.appendChild(frame);
  const theme = ['--ink', '--brand', '--ink-soft', '--ink-faint', '--paper-line', '--bg-soft']
    .map((name) => name + ':' + getComputedStyle(document.documentElement).getPropertyValue(name).trim())
    .filter((entry) => entry.split(':').slice(1).join(':')).join(';');
  const doc = frame.contentDocument;
  doc.open();
  doc.write(`<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><title>${esc(title)}</title>
    <style>:root{${theme}}</style><style>
      @page{size:A4;margin:14mm}*{box-sizing:border-box}
      body{margin:0;font-family:"Times New Roman",Times,serif;color:var(--ink);background:#fff;font-size:13px;line-height:1.55}
      .sheet{max-width:190mm;margin:0 auto;padding:6mm 0}
      header.doc{display:flex;justify-content:space-between;align-items:flex-start;border-bottom:2px solid var(--brand);padding-bottom:10px;margin-bottom:14px}
      .doc-brand{display:flex;gap:10px;align-items:center}.doc-logo{width:40px;height:40px;border-radius:8px;background:var(--brand);color:#fff;display:grid;place-items:center;font-weight:700;font-size:18px;overflow:hidden}.brand-img img{width:100%;height:100%;object-fit:contain}
      .doc-name{font-size:18px;font-weight:700}.doc-meta{font-size:11px;color:var(--ink-soft)}.doc-title{font-size:19px;margin:0 0 2px}.doc-code{font-size:12px;color:var(--ink-soft)}
      .party{display:flex;gap:24px;flex-wrap:wrap;margin:14px 0}.party div{font-size:12px}.party b{display:block;font-size:11px;color:var(--ink-faint);font-weight:700;margin-bottom:2px}
      .foot{margin-top:22px;font-size:10px;color:var(--ink-faint);text-align:center;border-top:1px solid var(--paper-line);padding-top:8px}
      .toolbar{display:none!important}
      table{width:100%;border-collapse:collapse;margin-top:8px;font-size:12px}
      th,td{border:1px solid var(--paper-line);padding:6px 8px;text-align:start}
      th{background:var(--bg-soft);font-size:11px}
      td.num,th.th-num{text-align:left;font-variant-numeric:tabular-nums}
      td.num{direction:ltr;unicode-bidi:isolate;white-space:nowrap}
    </style></head><body><div class="sheet">${bodyHtml}</div></body></html>`);
  doc.close();
  const cleanup = () => { if (frame.isConnected) frame.remove(); };
  frame.contentWindow.addEventListener('afterprint', cleanup, { once: true });
  setTimeout(() => {
    if (!frame.isConnected) return;
    frame.contentWindow.focus();
    frame.contentWindow.print();
  }, 250);
  setTimeout(cleanup, 60000);
}

const docHeader = (title, code) => `
  <header class="doc">
    <div class="doc-brand">
      ${brandMark('doc-logo', esc(brandDoc().trim().charAt(0)))}
      <div>
        <div class="doc-name">${esc(brandDoc())}</div>
        <div class="doc-meta">${esc(brandMeta())}</div>
      </div>
    </div>
    <div style="text-align:end">
      <h1 class="doc-title">${esc(title)}</h1>
      ${code ? `<div class="doc-code">${esc(code)}</div>` : ''}
      <div class="doc-meta">${dateAr(new Date().toISOString())}</div>
    </div>
  </header>`;

/* تذييل كل مطبوعة: توقيعا الطرفين واسم المصنع والتاريخ — نفس تاريخ ترويسة المستند. */
const docSign = (party, admin = 'المصنع') => `
    <div class="sign"><div>توقيع ${esc(party)}</div><div>توقيع ${esc(admin)}</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(new Date().toISOString())}</div>`;


/* ============================================================================
