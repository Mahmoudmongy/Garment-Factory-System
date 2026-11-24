   استيراد البيانات
   ========================================================================== */
/* أقسام الاستيراد: كل قسم ليه أعمدته ومفتاحه ووظيفة التحويل لمعاملات الـ RPC. */
const IMPORT_SECTIONS = [
  {
    key: 'customers',
    title: 'العملاء',
    hint: 'الاسم لازم. حرف التشغيل لو سبته فاضي بيتحدد تلقائي. العميل اللي اسمه أو تليفونه موجود بيتعدّى.',
    cols: ['الاسم', 'التليفون', 'العنوان', 'حرف التشغيل', 'ملاحظات'],
    required: [0],
    sample: 'محمود الجندي,01011550189,القاهرة,M,عميل قديم\nعبد الرحمن الجمل,01000000001,الجيزة,,',
    load: async () => {
      const rows = await view('customers');
      return {
        existing: rows,
        isDup: (c, all) => all.some((r) =>
          (r.name || '').trim() === c[0].trim()
          || (c[1] && (r.phone || '').trim() === c[1].trim())),
        rpc: 'rpc_create_customer',
        args: (c) => ({ p_name: c[0], p_phone: c[1] || null, p_letter: c[3] || null }),
      };
    },
  },
  {
    key: 'employees',
    title: 'الموظفين والصنايعية',
    hint: 'الاسم والتليفون لازم. الموظف اللي تليفونه موجود بيتعدّى. صورة البطاقة بتترفع بعدين من ملف كل موظف.',
    cols: ['الاسم', 'التليفون', 'تليفون تاني', 'الوظيفة', 'القسم', 'تاريخ التعيين', 'ملاحظات'],
    required: [0, 1],
    sample: 'محمد محمود,01011550189,,خياط,الإنتاج,2025-01-15,\nسيد الخياط,01000000002,,لياقات,الإنتاج,,',
    load: async () => {
      const rows = await view('workers');
      return {
        existing: rows,
        isDup: (c, all) => all.some((r) => (r.phone || '').trim() === c[1].trim()),
        rpc: 'rpc_create_employee',
        args: (c) => ({
          p_name: c[0], p_kind: 'worker', p_phone: c[1] || null,
          p_job_title: c[3] || null, p_hired_on: c[5] || null,
        }),
      };
    },
  },
  {
    key: 'fabric',
    title: 'أرصدة القماش الافتتاحية',
    hint: 'سطر لكل لون عند كل عميل. العميل بالكود (CUS0001) أو بالاسم زي ما هو متسجّل. سطور نفس العميل ونفس التاريخ بتتسجّل استلام واحد. العميل اللي اتسجّل له رصيد افتتاحي قبل كده بيتعدّى.',
    cols: ['العميل', 'اللون', 'الأمتار', 'التاريخ'],
    required: [0, 1, 2],
    sample: 'CUS0001,إسود,120,2026-01-01\nمحمود الجندي,كحلي,80,2026-01-01',
    load: async () => {
      const [customers, fabric] = await Promise.all([
        view('customers'), view('fabric'),
      ]);
      return {
        existing: fabric,
        isDup: (c, all, custId) => all.some((r) =>
          r.customer_id === custId && (r.colour || '').trim() === c[1].trim()),
        resolve: (c) => {
          const raw = c[0].trim();
          const byCode = customers.find((x) => (x.code || '').toUpperCase() === raw.toUpperCase());
          const byName = customers.find((x) => (x.name || '').trim() === raw);
          return (byCode || byName || {}).id || null;
        },
        rpc: 'rpc_receive_fabric',
        args: (c, ctx) => ({
          p_customer: ctx.custId, p_colour: c[1],
          p_quantity: Number(c[2]), p_date: c[3] || null,
          p_notes: 'رصيد افتتاحي',
        }),
      };
    },
  },
  {
    key: 'opening_cash',
    title: 'رصيد الخزنة والبنوك الافتتاحي',
    hint: 'سطر لكل حساب، بالاسم زي ما هو في صفحة الخزنة والحسابات. بيتسجّل حركة إيداع وصفها «رصيد افتتاحي». الحساب لازم يكون معمول الأول، والحساب اللي له رصيد افتتاحي قبل كده بيتعدّى.',
    cols: ['الحساب', 'المبلغ', 'التاريخ'],
    required: [0, 1],
    sample: 'الخزنة الرئيسية,50000,2026-01-01\nالبنك الأهلي,120000,2026-01-01',
    load: async () => {
      const [accounts, txns] = await Promise.all([
        view('accounts'), view('cash'),
      ]);
      return {
        existing: txns,
        isDup: (c, all, acctId) => all.some((r) =>
          r.account_id === acctId && (r.description || '').includes('رصيد افتتاحي')),
        resolve: (c) => {
          const raw = c[0].trim();
          return (accounts.find((a) => (a.name || '').trim() === raw)
            || accounts.find((a) => (a.code || '').toUpperCase() === raw.toUpperCase())
            || {}).id || null;
        },
        rpc: 'rpc_post_cash',
        args: (c, ctx) => ({
          p_account: ctx.custId, p_amount: Number(c[1]),
          p_category: 'capital', p_description: 'رصيد افتتاحي',
          p_date: c[2] || null,
        }),
      };
    },
  },
];

/* CSV بسيط: بيحترم علامات التنصيص والفواصل جوه النص. */
function parseCsv(text) {
  const rows = [];
  let row = [], cell = '', quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i += 1; }
      else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n') { row.push(cell); rows.push(row); row = []; cell = ''; }
    else if (ch !== '\r') cell += ch;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows
    .map((r) => r.map((c) => c.trim()))
    .filter((r) => r.some((c) => c !== ''));
}

async function pageImport() {
  const state = window.__importState || {};
  const sections = await Promise.all(IMPORT_SECTIONS.map(async (s) => {
    try { return { ...s, ctx: await s.load() }; }
    catch (e) { return { ...s, ctx: { error: humanError(e) } }; }
  }));

  app.innerHTML = `
    ${pageHead('استيراد البيانات',
      'احفظ شيت Excel بصيغة CSV UTF-8 (ملف ← حفظ باسم) وارفعه. كل سطر بيتراجع قبل ما يتسجّل حاجة، واللي موجود قبل كده بيتعدّى.')}

    ${sections.map((s) => `<div class="card">
      <h2 style="margin-top:0">${esc(s.title)}</h2>
      <p class="hint">${esc(s.hint)}</p>
      <div class="toolbar" style="margin-bottom:8px">
        <div style="display:flex;gap:8px;flex-wrap:wrap">
          <button class="btn btn-ghost btn-sm" data-tpl="${s.key}">تحميل النموذج</button>
          <label class="btn btn-primary btn-sm" style="cursor:pointer">
            اختار ملف CSV
            <input type="file" accept=".csv,text/csv" data-file="${s.key}" hidden>
          </label>
        </div>
      </div>
      <p class="hint" style="margin:0">الأعمدة: ${s.cols.map((c, i) =>
        s.required.includes(i) ? `${esc(c)} (لازم)` : esc(c)).join('، ')}</p>
      <div id="imp-${s.key}" style="margin-top:10px"></div>
    </div>`).join('')}`;

  /* تحميل النموذج: بنكتب CSV بترميز BOM عشان Excel يقرأ العربي صح. */
  app.querySelectorAll('[data-tpl]').forEach((b) => {
    b.onclick = () => {
      const s = sections.find((x) => x.key === b.dataset.tpl);
      const csv = `${s.cols.join(',')}\n${s.sample}\n`;
      const blob = new Blob(['\ufeff' + csv], { type: 'text/csv;charset=utf-8' });
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = `نموذج-${s.title}.csv`;
      a.click();
      URL.revokeObjectURL(a.href);
    };
  });

  app.querySelectorAll('[data-file]').forEach((input) => {
    input.onchange = async () => {
      const s = sections.find((x) => x.key === input.dataset.file);
      const file = input.files && input.files[0];
      if (!file) return;
      const text = await file.text();
      const rows = parseCsv(text.replace(/^\ufeff/, ''));
      /* أول صف عناوين لو مش أرقام — بنشيله عشان البيانات بس هي اللي تتسجل. */
      const body = rows.length && !/^\d/.test(rows[0][2] || '')
        && rows[0].some((c) => s.cols.some((col) => col.includes(c) || c.includes(col)))
        ? rows.slice(1) : rows;
      renderPreview(s, body, $(`#imp-${s.key}`));
    };
  });

  function renderPreview(s, rows, box) {
    if (s.ctx.error) { box.innerHTML = `<div class="err">${esc(s.ctx.error)}</div>`; return; }
    if (!rows.length) { box.innerHTML = '<div class="err">الملف فاضي</div>'; return; }

    const checked = rows.map((c) => {
      const missing = s.required.filter((i) => !(c[i] || '').trim());
      if (missing.length) return { c, ok: false, why: 'ناقص: ' + missing.map((i) => s.cols[i]).join('، ') };
      let custId = null;
      if (s.ctx.resolve) {
        custId = s.ctx.resolve(c);
        if (!custId) return { c, ok: false, why: 'مش موجود في النظام' };
      }
      if (s.ctx.isDup(c, s.ctx.existing, custId)) return { c, ok: false, why: 'موجود قبل كده — هيتعدّى' };
      return { c, ok: true, custId };
    });

    const good = checked.filter((r) => r.ok).length;
    box.innerHTML = `
      <div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>#</th>${s.cols.map((c) => `<th>${esc(c)}</th>`).join('')}<th>الحالة</th></tr></thead>
        <tbody>${checked.map((r, i) => `<tr>
          <td class="num">${num(i + 1)}</td>
          ${s.cols.map((_, j) => `<td>${esc(r.c[j] || '')}</td>`).join('')}
          <td>${r.ok ? '<span class="chip chip-done">هيتسجّل</span>'
            : `<span class="chip chip-idle">${esc(r.why)}</span>`}</td>
        </tr>`).join('')}</tbody>
      </table></div>
      <div style="margin-top:12px;display:flex;gap:8px;align-items:center;flex-wrap:wrap">
        <button class="btn btn-primary" id="impGo-${s.key}" ${good ? '' : 'disabled'}>
          استيراد ${num(good)} سطر</button>
        <span class="hint">${num(good)} جاهز · ${num(checked.length - good)} هيتعدّى</span>
      </div>`;

    const goBtn = $(`#impGo-${s.key}`);
    if (!goBtn) return;
    goBtn.onclick = async () => {
      goBtn.disabled = true;
      let ok = 0; const errs = [];
      for (const r of checked.filter((x) => x.ok)) {
        try {
          await rpc(s.ctx.rpc, s.ctx.args(r.c, { custId: r.custId }));
          ok += 1;
        } catch (e) { errs.push(`${r.c[0]} → ${humanError(e)}`); }
      }
      box.innerHTML = `<div class="ok">اتسجل ${num(ok)} سطر</div>
        ${errs.length ? `<div class="err" style="margin-top:8px">${errs.map(esc).join('<br>')}</div>` : ''}`;
      notify(`اتسجل ${ok} سطر`);
    };
  }
}

/* ============================================================================
