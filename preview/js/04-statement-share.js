/* ============================================================================
   كشف الحساب ومشاركته على واتساب
   ----------------------------------------------------------------------------
   كل شاشة عندها بياناتها الخاصة، فالموديول ده بيجمع الكشف من نفس المستندات
   اللي الشاشة بتقرأ منها، ويرسمه صورة أو PDF من غير أي مكتبة خارجية.
   ========================================================================== */

const STMT_COLUMNS = [
  { key: 'date', label: 'التاريخ', width: 110, align: 'right' },
  { key: 'desc', label: 'البيان', width: 478, align: 'right' },
  { key: 'debit', label: 'مدين', width: 120, align: 'left' },
  { key: 'credit', label: 'دائن', width: 120, align: 'left' },
  { key: 'balance', label: 'الرصيد', width: 140, align: 'left' },
];

const WORKER_COLUMNS = [
  { key: 'date', label: 'التاريخ', width: 120, align: 'right' },
  { key: 'desc', label: 'البيان', width: 430, align: 'right' },
  { key: 'qty', label: 'عدد القطع', width: 100, align: 'left' },
  { key: 'rate', label: 'سعر القطعة', width: 118, align: 'left' },
  { key: 'balance', label: 'الرصيد', width: 200, align: 'left' },
];

function stmtValue(row, key) {
  if (key === 'date') return dateAr(row.date);
  if (key === 'desc') return row.desc || '—';
  if (key === 'qty') return row.qty ? num(row.qty) : '—';
  if (key === 'rate') return row.rate ? stmtNum(row.rate) : '—';
  if (key === 'balance') return stmtNum(row.balance);
  return row[key] ? stmtNum(row[key]) : '—';
}

function stmtCellHtml(row, column) {
  const cls = column.align === 'left' ? ' class="num"' : '';
  const value = esc(stmtValue(row, column.key));
  return `<td${cls}>${column.key === 'balance' ? `<b>${value}</b>` : value}</td>`;
}

const stmtNum = (v) => Number(v || 0).toLocaleString('en-US', {
  minimumFractionDigits: 2, maximumFractionDigits: 2,
});
const stmtMoney = (v) => `${stmtNum(v)} ج.م`;

/* الـcanvas مابيورثش خط الصفحة؛ بنقرأ نفس خط الواجهة عشان الملف يطلع
   بنفس شكل البرنامج، وبنرجع لخط عربي قريب منه لو الصفحة مش متاحة. */
let stmtFontFamily = '';
function stmtAppFont() {
  if (stmtFontFamily) return stmtFontFamily;
  if (typeof document !== 'undefined' && document.body) {
    const family = getComputedStyle(document.body).fontFamily;
    if (family) return (stmtFontFamily = family);
  }
  return (stmtFontFamily = '"Times New Roman", Times, "Traditional Arabic", "Arabic Typesetting", serif');
}
const stmtFont = (size, weight) => `${weight || 'normal'} ${size}px ${stmtAppFont()}`;

/* الرسم على canvas مالوش CSS vars، فبنقرأ التوكنز مرة واحدة بدل تكرار الألوان. */
function stmtTheme() {
  const css = getComputedStyle(document.documentElement);
  const get = (name) => css.getPropertyValue(name).trim();
  return {
    brand: get('--brand') || 'teal', ink: get('--ink') || 'black',
    soft: get('--ink-soft') || 'dimgray', faint: get('--ink-faint') || 'gray',
    paper: get('--paper') || 'white', paperLine: get('--paper-line') || 'gainsboro',
    line: get('--line-strong') || 'silver', row: get('--row-hover') || 'whitesmoke',
  };
}

function stmtPhone(raw) {
  let s = String(raw || '').replace(/[^\d+]/g, '');
  if (s.startsWith('+')) s = s.slice(1);
  if (s.startsWith('00')) s = s.slice(2);
  if (/^0\d{9,10}$/.test(s)) s = '20' + s.slice(1);
  return s.length >= 8 ? s : '';
}

function stmtWithBalance(events) {
  const sorted = events.slice().sort((a, b) =>
    String(a.date || '').localeCompare(String(b.date || ''))
    || Number(a.seq || 0) - Number(b.seq || 0));
  let run = 0;
  const rows = sorted.map((e) => {
    run += Number(e.debit || 0) - Number(e.credit || 0);
    return { ...e, balance: run };
  });
  return rows.reverse();
}

function stmtTotals(stmt) {
  return stmt.totals || [];
}

async function loadCustomerStatement(id) {
  const [customers, deliveries, invoices, payments, notes] = await Promise.all([
    view('customers', { id }),
    view('customer_deliveries', { customer_id: id }),
    view('invoices', { customer_id: id }),
    view('payments', { customer_id: id }),
    table('credit_notes', { customer_id: id }),
  ]);
  const c = customers.find((x) => x.id === id);
  if (!c) throw new Error('E_NOT_FOUND');
  const events = [];
  deliveries.forEach((d) => events.push({
    date: d.delivery_date, seq: 1, debit: Number(d.amount || 0), credit: 0,
    desc: `تسليم ${d.code}${d.order_code ? ' — أمر ' + d.order_code : ''}${d.delivered_quantity ? ' — ' + num(d.delivered_quantity) + ' قطعة' : ''}`,
  }));
  invoices.forEach((i) => {
    if (i.status !== 'active' || i.has_delivery_lines) return;
    events.push({
      date: i.invoice_date, seq: 1, debit: Number(i.amount || 0), credit: 0,
      desc: `فاتورة ${i.code}${i.description ? ' — ' + i.description : ''}`,
    });
  });
  payments.forEach((p) => {
    if (p.status !== 'active') return;
    events.push({
      date: p.payment_date, seq: 2, debit: 0, credit: Number(p.amount || 0),
      desc: `دفعة ${p.code}${p.receipt_no ? ' — إيصال ' + p.receipt_no : ''}${p.notes ? ' — ' + p.notes : ''}`,
    });
  });
  notes.forEach((n) => {
    if (n.status !== 'active') return;
    events.push({
      date: n.note_date, seq: 3, debit: 0, credit: Number(n.amount || 0),
      desc: `إشعار دائن ${n.code}${n.reason ? ' — ' + n.reason : ''}`,
    });
  });
  const rows = stmtWithBalance(events);
  const debit = events.reduce((s, e) => s + Number(e.debit || 0), 0);
  const credit = events.reduce((s, e) => s + Number(e.credit || 0), 0);
  return {
    kind: 'customer', title: 'كشف حساب عميل', partyLabel: 'العميل',
    name: c.name, code: c.code, phone: c.phone, columns: STMT_COLUMNS, rows,
    totals: [
      { label: 'إجمالي المستحق', value: debit },
      { label: 'إجمالي المدفوع', value: credit },
      { label: 'المتبقي على العميل', value: debit - credit, grand: true },
    ],
  };
}

async function loadSupplierStatement(id) {
  const [suppliers, purchases, payments, returns] = await Promise.all([
    view('suppliers', { id }),
    table('purchases', { supplier_id: id }),
    table('supplier_payments', { supplier_id: id }),
    view('purchase_returns', { supplier_id: id }),
  ]);
  const s = suppliers.find((x) => x.id === id);
  if (!s) throw new Error('E_NOT_FOUND');
  const events = [];
  let purchasesTotal = 0;
  let paidTotal = 0;
  let returnsTotal = 0;
  let refundsTotal = 0;
  purchases.forEach((p) => {
    if (p.status !== 'active') return;
    const total = Number(p.items_total || 0) + Number(p.shipping || 0);
    purchasesTotal += total;
    events.push({
      date: p.purchase_date, seq: 1, debit: total, credit: 0,
      desc: `فاتورة شراء ${p.code}${p.notes ? ' — ' + p.notes : ''}`,
    });
    const paidNow = Number(p.paid_now || 0);
    if (paidNow > 0) {
      paidTotal += paidNow;
      events.push({
        date: p.purchase_date, seq: 2, debit: 0, credit: paidNow,
        desc: `مدفوع عند الشراء ${p.code}`,
      });
    }
  });
  payments.forEach((p) => {
    if (p.status !== 'active') return;
    const amount = Number(p.amount || 0);
    paidTotal += amount;
    events.push({
      date: p.payment_date, seq: 3, debit: 0, credit: amount,
      desc: `سداد ${p.code}${p.notes ? ' — ' + p.notes : ''}`,
    });
  });
  returns.forEach((r) => {
    if (r.status !== 'active') return;
    const total = Number(r.total || 0);
    const refunded = Number(r.refunded_amount || 0);
    returnsTotal += total;
    refundsTotal += refunded;
    events.push({
      date: r.return_date, seq: 4, debit: 0, credit: total,
      desc: `مرتجع مشتريات ${r.code}${r.reason ? ' — ' + r.reason : ''}`,
    });
    if (refunded > 0) {
      events.push({
        date: r.return_date, seq: 5, debit: refunded, credit: 0,
        desc: `مبلغ مسترد من المرتجع ${r.code}`,
      });
    }
  });
  const rows = stmtWithBalance(events);
  return {
    kind: 'supplier', title: 'كشف حساب مورد', partyLabel: 'المورد',
    name: s.name, code: s.code, phone: s.phone, columns: STMT_COLUMNS, rows,
    totals: [
      { label: 'إجمالي المشتريات', value: purchasesTotal },
      { label: 'صافي المرتجعات', value: returnsTotal - refundsTotal },
      { label: 'إجمالي المسدد', value: paidTotal },
      { label: 'المتبقي للمورد', value: purchasesTotal - returnsTotal - paidTotal + refundsTotal, grand: true },
    ],
  };
}

async function loadWorkerStatement(id) {
  const [workers, assignments, payments] = await Promise.all([
    view('workers', { id }),
    view('assignments', { employee_id: id }),
    table('worker_payments', { employee_id: id }),
  ]);
  const w = workers.find((x) => x.id === id);
  if (!w) throw new Error('E_NOT_FOUND');
  const events = [];
  assignments.filter((a) => a.received_at).forEach((a) => {
    const accepted = Number(a.accepted_qty || 0);
    const wage = Number(a.wage_amount || 0);
    events.push({
      date: a.received_at, seq: 1, debit: wage, credit: 0,
      qty: accepted, rate: accepted > 0 ? wage / accepted : Number(a.rate || 0),
      desc: `استلام ${stageAr(a.stage_code)}${a.rejected_qty ? ' — مرفوض ' + num(a.rejected_qty) : ''}`,
    });
  });
  payments.forEach((p) => {
    if (p.status !== 'active') return;
    events.push({
      date: p.payment_date, seq: 2, debit: 0, credit: Number(p.amount || 0),
      desc: `دفعة أجر ${p.code}${p.notes ? ' — ' + p.notes : ''}`,
    });
  });
  const rows = stmtWithBalance(events);
  return {
    kind: 'worker', title: 'كشف حساب صنايعي', partyLabel: 'الصنايعي',
    name: w.name, code: w.code, phone: w.phone, columns: WORKER_COLUMNS, rows,
    totals: [
      { label: 'إجمالي الأجر', value: Number(w.earned_total || 0) },
      { label: 'إجمالي المصروف', value: Number(w.paid_total || 0) },
      Number(w.remaining_due) < -0.005
        ? { label: 'مدفوع زيادة (رصيد له على المصنع)', value: -Number(w.remaining_due), grand: true }
        : { label: 'المتبقي له', value: Number(w.remaining_due || 0), grand: true },
    ],
  };
}

const loadStatement = (kind, id) => (kind === 'customer'
  ? loadCustomerStatement(id)
  : kind === 'supplier' ? loadSupplierStatement(id) : loadWorkerStatement(id));

function statementShareText(stmt) {
  const lines = [
    `${stmt.title} — ${stmt.name}`,
    stmt.code ? `الكود: ${stmt.code}` : '',
    ...stmtTotals(stmt).map((t) => `${t.label}: ${stmtMoney(t.value)}`),
    `التاريخ: ${dateAr(todayISO())}`,
  ];
  return lines.filter(Boolean).join('\n');
}

function statementPreviewHtml(stmt) {
  return `<div class="tbl-wrap" style="max-height:42vh;overflow:auto">
    <table class="tbl">
      <thead><tr>${stmt.columns.map((c) => `<th${c.align === 'left' ? ' class="th-num"' : ''}>${esc(c.label)}</th>`).join('')}</tr></thead>
      <tbody>${stmt.rows.map((r) => `<tr>${stmt.columns.map((c) => stmtCellHtml(r, c)).join('')}</tr>`).join('') || `<tr><td colspan="${stmt.columns.length}" class="hint">مفيش حركات على الحساب</td></tr>`}</tbody>
    </table>
  </div>
  <div class="grid g4" style="margin-top:10px">
    ${stmtTotals(stmt).map((t) => `<div class="card tight"><div class="lbl">${esc(t.label)}</div>
      <b style="font-size:1.05rem;color:${t.grand ? 'var(--brand)' : 'inherit'}">${stmtMoney(t.value)}</b></div>`).join('')}
  </div>`;
}

function statementDocHtml(stmt) {
  return `
    ${docHeader(stmt.title, stmt.code)}
    <div class="party">
      <div><b>${esc(stmt.partyLabel)}</b>${esc(stmt.name)}</div>
      <div><b>الكود</b>${esc(stmt.code || '—')}</div>
      <div><b>التليفون</b><span dir="ltr">${esc(stmt.phone || '—')}</span></div>
    </div>
    <table>
      <thead><tr>${stmt.columns.map((c) => `<th${c.align === 'left' ? ' class="th-num"' : ''}>${esc(c.label)}</th>`).join('')}</tr></thead>
      <tbody>${stmt.rows.map((r) => `<tr>${stmt.columns.map((c) => stmtCellHtml(r, c)).join('')}</tr>`).join('') || `<tr><td colspan="${stmt.columns.length}">مفيش حركات</td></tr>`}</tbody>
    </table>
    <table class="totals">
      ${stmtTotals(stmt).map((t) => `<tr${t.grand ? ' class="grand"' : ''}><td>${esc(t.label)}</td><td>${stmtMoney(t.value)}</td></tr>`).join('')}
    </table>
    <div class="sign"><div>توقيع ${esc(stmt.partyLabel)}</div><div>توقيع الإدارة</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(todayISO())}</div>`;
}

function printStatementDoc(stmt) {
  printDoc(`${stmt.title} — ${stmt.name}`, statementDocHtml(stmt));
}

/* ---------------------------------------------------------------- canvas */
function stmtFitText(ctx, text, maxWidth) {
  const value = String(text == null ? '' : text);
  if (ctx.measureText(value).width <= maxWidth) return value;
  let s = value;
  while (s.length > 1 && ctx.measureText(s + '…').width > maxWidth) s = s.slice(0, -1);
  return s + '…';
}

function stmtDrawCell(ctx, text, x, width, y, align, font, color) {
  ctx.font = font;
  ctx.fillStyle = color;
  ctx.textAlign = align === 'left' ? 'left' : align === 'center' ? 'center' : 'right';
  const pad = 8;
  const tx = align === 'left' ? x + pad : align === 'center' ? x + width / 2 : x + width - pad;
  ctx.fillText(stmtFitText(ctx, text, width - pad * 2), tx, y);
}

function statementCanvas(stmt, rows, opts) {
  const o = opts || {};
  const DPR = 2;
  const W = 1080;
  const margin = 56;
  const contentW = W - margin * 2;
  const headerH = 250;
  const tableHeadH = 46;
  const rowH = 54;
  const totalsH = 180;
  const footH = 52;
  const showTotals = o.showTotals !== false;
  const H = o.tall
    ? headerH + tableHeadH + rows.length * rowH + (showTotals ? totalsH : 0) + footH + 24
    : 1527;
  const theme = stmtTheme();
  const canvas = document.createElement('canvas');
  canvas.width = W * DPR;
  canvas.height = H * DPR;
  const ctx = canvas.getContext('2d');
  ctx.scale(DPR, DPR);
  ctx.direction = 'rtl';
  ctx.textBaseline = 'middle';
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, W, H);

  /* الهوية */
  ctx.fillStyle = theme.brand;
  ctx.fillRect(0, 0, W, 10);
  /* المربع بيلفّ حول الشعار المرفوع؛ ولو مفيش شعار بيرجع لحرف الاسم زي الأول */
  ctx.save();
  ctx.beginPath();
  if (ctx.roundRect) ctx.roundRect(W - margin - 56, 38, 56, 56, 12);
  else ctx.rect(W - margin - 56, 38, 56, 56);
  ctx.clip();
  if (BRAND_IMAGE) {
    ctx.drawImage(BRAND_IMAGE, W - margin - 56, 38, 56, 56);
  } else {
    ctx.fillStyle = theme.brand;
    ctx.fill();
    ctx.fillStyle = '#fff';
    ctx.textAlign = 'center';
    ctx.font = stmtFont(28, 'bold');
    ctx.fillText(brandDoc().trim().charAt(0), W - margin - 28, 67);
  }
  ctx.restore();
  ctx.textAlign = 'right';
  ctx.fillStyle = theme.ink;
  ctx.font = stmtFont(24, 'bold');
  ctx.fillText(brandDoc(), W - margin - 68, 54);
  ctx.font = stmtFont(13);
  ctx.fillStyle = theme.faint;
  ctx.fillText(brandMeta(), W - margin - 68, 80);

  ctx.textAlign = 'left';
  ctx.fillStyle = theme.brand;
  ctx.font = stmtFont(26, 'bold');
  ctx.fillText(stmt.title, margin, 54);
  ctx.fillStyle = theme.soft;
  ctx.font = stmtFont(14);
  ctx.fillText(`${stmt.partyLabel}: ${stmt.name}`, margin, 82);
  ctx.fillText(`الكود: ${stmt.code || '—'}   |   ${dateAr(todayISO())}`, margin, 106);
  if (o.pages > 1) {
    ctx.textAlign = 'left';
    ctx.fillStyle = theme.faint;
    ctx.font = stmtFont(12);
    ctx.fillText(`صفحة ${o.page} من ${o.pages}`, margin, 132);
  }
  if (stmt.phone) {
    ctx.textAlign = 'right';
    ctx.fillStyle = theme.soft;
    ctx.font = stmtFont(14);
    ctx.fillText(`هاتف: ${stmt.phone}`, W - margin, 106);
  }

  ctx.strokeStyle = theme.line;
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.moveTo(margin, 148);
  ctx.lineTo(W - margin, 148);
  ctx.stroke();

  /* رأس الجدول */
  let right = margin + contentW;
  const cols = stmt.columns.map((c) => {
    const box = { ...c, x: right - c.width };
    right -= c.width;
    return box;
  });
  const tableY = headerH;
  ctx.fillStyle = theme.paper;
  ctx.fillRect(margin, tableY, contentW, tableHeadH);
  ctx.fillStyle = theme.ink;
  cols.forEach((c) => stmtDrawCell(ctx, c.label, c.x, c.width, tableY + tableHeadH / 2,
    c.align, stmtFont(14, 'bold'), theme.ink));

  /* السطور */
  let y = tableY + tableHeadH;
  rows.forEach((r, i) => {
    if (i % 2 === 1) {
      ctx.fillStyle = theme.row;
      ctx.fillRect(margin, y, contentW, rowH);
    }
    const values = {};
    stmt.columns.forEach((c) => { values[c.key] = stmtValue(r, c.key); });
    cols.forEach((c) => stmtDrawCell(ctx, values[c.key] || '', c.x, c.width, y + rowH / 2,
      c.align, stmtFont(c.key === 'balance' ? 14 : 13, c.key === 'balance' ? 'bold' : 'normal'), theme.ink));
    ctx.strokeStyle = theme.paperLine;
    ctx.beginPath();
    ctx.moveTo(margin, y + rowH);
    ctx.lineTo(W - margin, y + rowH);
    ctx.stroke();
    y += rowH;
  });
  if (!rows.length) {
    ctx.fillStyle = theme.faint;
    ctx.font = stmtFont(15);
    ctx.textAlign = 'center';
    ctx.fillText('مفيش حركات على الحساب', W / 2, y + rowH / 2);
    y += rowH;
  }

  /* الإجماليات */
  if (showTotals) {
    const totals = stmtTotals(stmt);
    const boxH = Math.min(totalsH, totals.length * 42 + 24);
    const boxY = y + 12;
    ctx.fillStyle = theme.paper;
    ctx.fillRect(margin, boxY, contentW, boxH);
    let ty = boxY + 22;
    totals.forEach((t) => {
      const font = stmtFont(t.grand ? 16 : 14, t.grand ? 'bold' : 'normal');
      ctx.font = font;
      ctx.fillStyle = t.grand ? theme.brand : theme.ink;
      ctx.textAlign = 'right';
      ctx.fillText(t.label, W - margin - 14, ty);
      ctx.textAlign = 'left';
      ctx.fillText(stmtMoney(t.value), margin + 14, ty);
      ty += t.grand ? 38 : 30;
    });
    y = boxY + boxH;
  }

  /* التذييل */
  ctx.textAlign = 'center';
  ctx.fillStyle = theme.faint;
  ctx.font = stmtFont(11);
  const note = o.note ? `${o.note} — ` : '';
  ctx.fillText(`${note}${brandApp()} — ${dateAr(todayISO())}`, W / 2, H - 24);

  return canvas;
}

function canvasBlob(canvas, type, quality) {
  return new Promise((resolve, reject) => {
    canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new Error('canvas export failed'))),
      type, quality);
  });
}

async function statementImageBlob(stmt) {
  const LIMIT = 150;
  const rows = stmt.rows.slice(0, LIMIT);
  const note = stmt.rows.length > rows.length
    ? `أحدث ${rows.length} حركة من ${stmt.rows.length} — الإجماليات محسوبة على الكل` : '';
  const canvas = statementCanvas(stmt, rows, { tall: true, showTotals: true, note });
  return canvasBlob(canvas, 'image/png');
}

function statementPageCanvases(stmt) {
  const perPage = 17;
  const chunks = [];
  for (let i = 0; i < Math.max(1, stmt.rows.length); i += perPage) {
    chunks.push(stmt.rows.slice(i, i + perPage));
  }
  return chunks.map((rows, i) => statementCanvas(stmt, rows, {
    page: i + 1, pages: chunks.length, showTotals: i === chunks.length - 1,
  }));
}

/* PDF بسيط من صور JPEG: كل صفحة A4، والصورة بتملأ المساحة المطبوعة. */
function statementPdfFromJpegs(images) {
  const enc = new TextEncoder();
  const parts = [];
  let length = 0;
  const push = (value) => {
    const bytes = typeof value === 'string' ? enc.encode(value) : value;
    parts.push(bytes);
    length += bytes.length;
  };
  const offsets = [];
  const addObj = (n, body) => {
    offsets[n] = length;
    push(`${n} 0 obj\n${body}\nendobj\n`);
  };
  const addStream = (n, dict, bytes) => {
    offsets[n] = length;
    push(`${n} 0 obj\n${dict}\nstream\n`);
    push(bytes);
    push('\nendstream\nendobj\n');
  };

  push('%PDF-1.4\n');
  push(new Uint8Array([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]));
  addObj(1, '<< /Type /Catalog /Pages 2 0 R >>');
  const kids = images.map((_, i) => `${3 + i * 3} 0 R`).join(' ');
  addObj(2, `<< /Type /Pages /Kids [${kids}] /Count ${images.length} >>`);

  const pageW = 595.28;
  const pageH = 841.89;
  const margin = 18;
  images.forEach((img, i) => {
    const pageObj = 3 + i * 3;
    const imgObj = pageObj + 1;
    const contentObj = pageObj + 2;
    const scale = Math.min((pageW - margin * 2) / img.width, (pageH - margin * 2) / img.height);
    const w = img.width * scale;
    const h = img.height * scale;
    const x = (pageW - w) / 2;
    const y = (pageH - h) / 2;
    addObj(pageObj, `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pageW} ${pageH}] `
      + `/Resources << /XObject << /Im${i} ${imgObj} 0 R >> >> /Contents ${contentObj} 0 R >>`);
    addStream(imgObj, `<< /Type /XObject /Subtype /Image /Width ${img.width} `
      + `/Height ${img.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 `
      + `/Filter /DCTDecode /Length ${img.bytes.length} >>`, img.bytes);
    const content = `q\n${w.toFixed(2)} 0 0 ${h.toFixed(2)} ${x.toFixed(2)} ${y.toFixed(2)} cm\n/Im${i} Do\nQ\n`;
    addStream(contentObj, `<< /Length ${enc.encode(content).length} >>`, enc.encode(content));
  });

  const xref = length;
  const maxObj = 2 + images.length * 3;
  push(`xref\n0 ${maxObj + 1}\n0000000000 65535 f \n`);
  for (let n = 1; n <= maxObj; n += 1) {
    push(`${String(offsets[n] || 0).padStart(10, '0')} 00000 n \n`);
  }
  push(`trailer\n<< /Size ${maxObj + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`);
  return new Blob(parts, { type: 'application/pdf' });
}

async function statementPdfBlob(stmt) {
  const canvases = statementPageCanvases(stmt);
  const images = [];
  for (const canvas of canvases) {
    const blob = await canvasBlob(canvas, 'image/jpeg', 0.92);
    images.push({
      bytes: new Uint8Array(await blob.arrayBuffer()),
      width: canvas.width,
      height: canvas.height,
    });
  }
  return statementPdfFromJpegs(images);
}

function downloadBlob(blob, filename) {
  const a = document.createElement('a');
  const url = URL.createObjectURL(blob);
  a.href = url;
  a.download = filename;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 5000);
}

async function shareStatementBlob(stmt, blob, filename) {
  const file = typeof File !== 'undefined'
    ? new File([blob], filename, { type: blob.type }) : null;
  if (file && navigator.canShare && navigator.canShare({ files: [file] })) {
    try {
      await navigator.share({ files: [file], title: stmt.title, text: statementShareText(stmt) });
      return true;
    } catch (e) {
      if (e && e.name === 'AbortError') return true;
    }
  }
  downloadBlob(blob, filename);
  const phone = stmtPhone(stmt.phone);
  const url = `https://wa.me/${phone}?text=${encodeURIComponent(statementShareText(stmt))}`;
  window.open(url, '_blank', 'noopener');
  notify('تم تنزيل الكشف — ارفقه في محادثة واتساب');
  return false;
}

function statementFilename(stmt, ext) {
  const code = String(stmt.code || 'statement').replace(/[^\w-]+/g, '-');
  return `account-statement-${code}-${todayISO()}.${ext}`;
}

function openStatementShare(kind, id) {
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<div class="modal modal-wide">
    <div class="modal-head"><h3>كشف الحساب</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button></div>
    <p class="hint">بنجهّز الكشف من نفس المستندات المسجلة…</p>
  </div>`;
  document.body.appendChild(mask);
  const close = () => mask.remove();
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
  mask.tabIndex = -1;
  mask.focus();

  loadStatement(kind, id).then((stmt) => {
    if (!mask.isConnected) return;
    mask.innerHTML = `<div class="modal modal-wide">
      <div class="modal-head"><h3>${esc(stmt.title)} — ${esc(stmt.name)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button></div>
      <p class="hint">راجع الكشف، وبعدين ابعته للعميل/المورد/الصنايعي على واتساب كصورة أو PDF.</p>
      ${statementPreviewHtml(stmt)}
      <div class="acts" style="flex-wrap:wrap">
        <button type="button" class="btn btn-primary" id="stmtSharePdf" disabled>${btnIcon('share', 'واتساب PDF')}</button>
        <button type="button" class="btn btn-ghost" id="stmtShareImg" disabled>${btnIcon('share', 'واتساب صورة')}</button>
        <button type="button" class="btn btn-ghost" id="stmtPrint">${btnIcon('printer', 'طباعة / حفظ PDF')}</button>
        <button type="button" class="btn btn-ghost" data-cancel>إغلاق</button>
      </div>
      <div class="hint" id="stmtStatus">بنجهّز الملفات…</div>
    </div>`;
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
    mask.onclick = (e) => { if (e.target === mask) close(); };
    const pdfBtn = mask.querySelector('#stmtSharePdf');
    const imgBtn = mask.querySelector('#stmtShareImg');
    const printBtn = mask.querySelector('#stmtPrint');
    const status = mask.querySelector('#stmtStatus');
    let pdfBlob = null;
    let imgBlob = null;

    const ready = () => {
      if (pdfBlob) pdfBtn.disabled = false;
      if (imgBlob) imgBtn.disabled = false;
      if (pdfBlob || imgBlob) status.textContent = 'الملفات جاهزة — اختار الصيغة اللي تحبها.';
    };
    const share = async (blob, ext, button) => {
      if (!blob) return;
      button.disabled = true;
      status.textContent = 'بنجهّز الملف…';
      try {
        await shareStatementBlob(stmt, blob, statementFilename(stmt, ext));
        status.textContent = 'تم تجهيز الكشف.';
      } catch (e) {
        status.textContent = humanError(e);
      } finally {
        button.disabled = false;
      }
    };
    pdfBtn.onclick = () => share(pdfBlob, 'pdf', pdfBtn);
    imgBtn.onclick = () => share(imgBlob, 'png', imgBtn);
    printBtn.onclick = () => printStatementDoc(stmt);

    Promise.allSettled([
      statementImageBlob(stmt).then((blob) => { imgBlob = blob; }),
      statementPdfBlob(stmt).then((blob) => { pdfBlob = blob; }),
    ]).then((results) => {
      ready();
      const failed = results.filter((r) => r.status === 'rejected');
      if (failed.length) status.textContent = humanError(failed[0].reason);
    });
  }).catch((e) => {
    if (!mask.isConnected) return;
    mask.innerHTML = `<div class="modal">
      <div class="modal-head"><h3>تعذر تجهيز الكشف</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button></div>
      <div class="err">${esc(humanError(e))}</div>
      <div class="acts"><button type="button" class="btn btn-ghost" data-cancel>إغلاق</button></div>
    </div>`;
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  });
}
