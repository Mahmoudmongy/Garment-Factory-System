/* ------------------------------------------------------------------ الشنط */
/* Bundles read colour → size when the order has colours, size only otherwise. */
function bundlesTable(bundles, order) {
  const live = (bundles || []).filter((b) => b.status !== 'cancelled');
  if (!live.length) return '<div class="empty">لسه ما اتعملش قص</div>';

  const { hasColour, groups } = groupBundles(sortBundles(live));
  const head = `<thead><tr>
      <th style="width:28px"></th><th>الكود التشغيلي</th><th>الكود</th><th>المقاس</th>
      ${hasColour ? '<th>اللون</th>' : ''}
      <th class="th-num">الكمية</th><th>المرحلة</th><th>الحالة</th><th></th>
    </tr></thead>`;

  const body = groups.map((g) => {
    // A bundle cut by size alone has no colour, so the title is just its size.
    const title = g.colour
      ? `${esc(g.colour_label)} — مقاس ${esc(g.size)}`
      : `مقاس ${esc(g.size)}`;
    const rows = g.bundles.map((b) => `<tr>
        <td><input type="checkbox" class="bnd-pick" value="${esc(b.id)}"
          data-code="${esc(b.code)}" aria-label="اختر ${esc(b.code)}"></td>
        <td><span class="mono hint">${esc(b.first_code || '—')}</span></td>
        <td><span class="mono">${esc(b.code)}</span></td>
        <td>${esc(b.size)}</td>
        ${hasColour ? `<td>${esc(colourAr(b.colour_label))}</td>` : ''}
        <td class="num">${num(b.quantity)}</td>
        <td>${esc(b.current_stage_name || (b.current_stage ? stageName(b.current_stage) : '—'))}</td>
        <td>${chip(b.status)}</td>
        <td class="actions">
          <button class="btn btn-ghost btn-sm" data-editqty="${esc(b.id)}"
            data-qty="${esc(b.quantity)}" data-code="${esc(b.code)}">العدد</button>
          <button class="btn btn-ghost btn-sm" data-split="${esc(b.id)}"
            data-qty="${esc(b.quantity)}" data-code="${esc(b.code)}">تقسيم</button>
        </td>
      </tr>`).join('');

    return `<tr class="grp"><td colspan="${hasColour ? 9 : 8}"
        style="background:var(--bg-soft);font-weight:700">
        ${title} · <span class="hint">${num(g.bundles.length)} شنطة · ${num(g.quantity)} قطعة</span>
      </td></tr>${rows}`;
  }).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}</tbody></table></div>`;
}

/* زرارا صف المرحلة: «استلم اللي رجع» للكمية اللي مع الصنايعي، و«سلّم
   لصنايعي» للكمية اللي لسه برّه. عند الكميات الجزئية الاتنين مطلوبين،
   فالنص بيقول هدف كل واحد بدل استلم/سلّم المجردين. */
function stageAction(s) {
  const inFlight = Number(s.in_flight_qty) > 0;
  const done = s.status === 'done';
  const btns = [];
  if (inFlight) {
    btns.push(`<button class="btn btn-primary btn-sm" data-act="receive"
      data-stage="${esc(s.code)}">استلم اللي رجع (${num(s.in_flight_qty)})</button>`);
  }
  if (s.deps_done && !done) {
    btns.push(`<button class="btn btn-ghost btn-sm" data-act="assign"
      data-stage="${esc(s.code)}">سلّم لصنايعي</button>`);
  }
  return btns.length ? `<div style="display:flex;gap:6px">${btns.join('')}</div>` : '—';
}

/* ------------------------------------------------------------------ تفاصيل الأمر
   خمس تبويبات زي المرجع: الإنتاج · الشنط · التسليم والمرتجعات · التكلفة · السجل.
   التبويب بيتحفظ في الهاش (#order/<id>/<tab>) عشان تحديث الصفحة يرجّعك لنفس المكان. */
const ORDER_TABS = [
  ['production', 'الإنتاج'],
  ['cutting', 'أوامر القص'],
  ['bundles', 'الشنط'],
  ['delivery', 'التسليم والمرتجعات'],
  ['costing', 'التكلفة'],
  ['log', 'السجل'],
];

/* مصفوفة التسليم: صف لكل (لون/مقاس) وسبع خانات زي المرجع.
   المطلوب من أمر التشغيل، واتقص من الشنط، وجاهز من الشنط اللي عدّت آخر مرحلة،
   واتسلّم من أذون التسليم، والمرتجع من مرتجعات العميل. */
function deliveryMatrix(order, bundles, deliveryReady, deliveries, returns, hasColour) {
  const key = (c, s) => (c || '') + '||' + (s || '');
  const rows = new Map();
  const touch = (c, s) => {
    const k = key(c, s);
    if (!rows.has(k)) {
      rows.set(k, { colour: c || '', size: s || '', required: 0, cut: 0,
        ready: 0, delivered: 0, returned: 0, returnedStock: 0 });
    }
    return rows.get(k);
  };

  bundles.forEach((b) => {
    const r = touch(b.colour || '', b.size || '');
    r.cut += Number(b.quantity || 0);
  });

  deliveryReady.forEach((r) => {
    touch(r.colour || r.color || '', r.size || '').ready += Number(r.ready_quantity || 0);
  });

  deliveries.forEach((d) => {
    (d.lines || []).forEach((l) => {
      touch(l.colour || l.color || '', l.size || '').delivered += Number(l.quantity || 0);
    });
  });

  returns.filter((r) => r.status === 'active').forEach((r) => {
    const row = touch(r.colour || '', r.size || '');
    row.returned += Number(r.quantity || 0);
    if (r.disposition === 'stock') row.returnedStock += Math.max(0, Number(r.quantity || 0) - Number(r.credited_quantity || 0));
  });

  if (!rows.size) return '<div class="empty">لسه ما اتعملش قص</div>';

  const list = [...rows.values()].sort((a, b) => {
    if (a.colour !== b.colour) return a.colour.localeCompare(b.colour, 'ar');
    return sizeCmp(a.size, b.size);
  });

  /* المتاح = الجاهز − المسلّم + المرتجع المصنف مخزونًا. إعادة التشغيل لا تعود للجاهز قبل إتمامها. */
  const available = (r) => Math.max(0, r.ready - r.delivered + r.returnedStock);
  const tot = list.reduce((a, r) => ({
    required: a.required + r.required, cut: a.cut + r.cut, ready: a.ready + r.ready,
    delivered: a.delivered + r.delivered, returned: a.returned + r.returned,
    returnedStock: a.returnedStock + r.returnedStock,
  }), { required: 0, cut: 0, ready: 0, delivered: 0, returned: 0, returnedStock: 0 });

  const head = `<thead><tr>
    <th>${hasColour ? 'اللون / المقاس' : 'المقاس'}</th>
    <th class="th-num">المطلوب</th><th class="th-num">اتقص</th><th class="th-num">جاهز</th>
    <th class="th-num">اتسلّم</th><th class="th-num">مرتجع</th><th class="th-num">متاح للتسليم</th>
  </tr></thead>`;

  const body = list.map((r) => `<tr>
    <td><b>${esc(hasColour ? colourAr(r.colour) : r.size)}</b>${
    hasColour ? ` <span class="hint">/ ${esc(r.size)}</span>` : ''}</td>
    <td class="num">${num(r.required)}</td>
    <td class="num">${num(r.cut)}</td>
    <td class="num">${num(r.ready)}</td>
    <td class="num">${num(r.delivered)}</td>
    <td class="num">${r.returned ? num(r.returned) : '<span class="muted">—</span>'}</td>
    <td class="num"><b>${num(available(r))}</b></td>
  </tr>`).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}
    <tr class="grp">
      <td>الإجمالي</td>
      <td class="num">${num(tot.required)}</td><td class="num">${num(tot.cut)}</td>
      <td class="num">${num(tot.ready)}</td><td class="num">${num(tot.delivered)}</td>
      <td class="num">${num(tot.returned)}</td>
      <td class="num"><b>${num(tot.ready - tot.delivered + tot.returnedStock)}</b></td>
    </tr>
    </tbody></table></div>`;
}

function sizeMatrix(rows, hasColour) {
  const sizes = [...new Set(rows.map((r) => r.size))].sort(sizeCmp);
  if (!sizes.length) return '<div class="empty">لسه ما اتعملش قص</div>';

  const colours = hasColour
    ? [...new Set(rows.map((r) => r.colour || ''))].sort((a, b) => a.localeCompare(b, 'ar'))
    : [''];
  // Split bundles produce several rows for the same colour+size, so the cells
  // must add up — a plain Map over rows keeps only the last one.
  const cell = new Map();
  rows.forEach((r) => {
    const k = (r.colour || '') + '||' + r.size;
    cell.set(k, (cell.get(k) || 0) + Number(r.cut_qty));
  });
  const total = rows.reduce((s, r) => s + Number(r.cut_qty), 0);

  const head = `<thead><tr><th>${hasColour ? 'اللون' : 'المقاس'}</th>
    ${sizes.map((s) => `<th class="th-num">${esc(s)}</th>`).join('')}
    <th class="th-num">الإجمالي</th></tr></thead>`;

  const body = colours.map((c) => {
    const vals = sizes.map((s) => cell.get(c + '||' + s) || 0);
    const rowTotal = vals.reduce((a, b) => a + b, 0);
    return `<tr>
      <td><b>${esc(hasColour ? colourAr(c) : (c || 'الكل'))}</b></td>
      ${vals.map((v) => `<td class="num">${v ? num(v) : '<span class="muted">—</span>'}</td>`).join('')}
      <td class="num"><b>${num(rowTotal)}</b></td>
    </tr>`;
  }).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}
    <tr class="grp"><td colspan="${sizes.length + 2}">
      الإجمالي <b>${num(total)}</b> قطعة</td></tr>
    </tbody></table></div>`;
}

/* تفصيل التكلفة: 12 بند زي المرجع، وكل بند بيتحسب من الحركات الحقيقية. */
function costingRows(o, cost) {
  const expectedRevenue = Number(cost.expected_revenue || 0);
  const actualRevenue = Number(cost.actual_revenue || 0);
  const invoiced = Number(cost.invoiced || 0);
  const wages = Number(cost.wages || 0);
  const materials = Number(cost.materials || 0);
  const shipping = Number(cost.shipping || 0);
  const direct = Number(cost.direct_expenses || 0);
  const overhead = Number(cost.overhead || 0);
  const totalCost = Number(cost.total_cost || 0);
  const finished = Number(cost.finished || o.finished_quantity || 0);
  const perPiece = finished > 0 ? totalCost / finished : null;

  return [
    ['الإيراد المتوقع', expectedRevenue, 'الكمية المطلوبة × سعر القطعة'],
    ['الإيراد الفعلي', actualRevenue, 'صافي الكمية المسلّمة بعد المرتجعات × سعر القطعة'],
    ['المفوتر', invoiced, 'إجمالي الفواتير المسجلة على الأمر'],
    ['الأجور', wages, 'أجور المراحل المقبولة المسجلة في أذون الاستلام'],
    ['الخامات والمستلزمات', materials, 'المستلزمات المملوكة للمصنع والمصروفة على الأمر'],
    ['الشحن', shipping, 'مصروفات الشحن المسجلة على مشتريات الأمر'],
    ['مصروفات مباشرة', direct, 'مصروفات مسجلة مباشرة على الأمر'],
    ['نصيب المصروفات العامة', overhead, 'التوزيع الشهري على أساس القطع المقبولة في المرحلة النهائية'],
    ['إجمالي التكلفة', totalCost, 'التكلفة المباشرة + نصيب المصروفات العامة'],
    ['تكلفة القطعة', perPiece, 'إجمالي التكلفة ÷ القطع المقبولة في آخر مرحلة'],
    ['الربح المتوقع', cost.expected_profit == null ? null : Number(cost.expected_profit), 'الإيراد المتوقع − إجمالي التكلفة'],
    ['الربح الفعلي', cost.actual_profit == null ? null : Number(cost.actual_profit), 'الإيراد الفعلي − إجمالي التكلفة'],
  ];
}
/* بنود التكلفة التي لها حركات تفصيلية بالتاريخ. */
const COST_DRILL = new Set(['الأجور', 'الخامات والمستلزمات', 'الشحن',
  'مصروفات مباشرة', 'نصيب المصروفات العامة', 'المفوتر']);

function costLines(label, ctx) {
  const { o, exps } = ctx;
  if (label === 'الأجور') {
    return (ctx.assigns || []).filter((a) => Number(a.wage_amount || 0) > 0).map((a) => ({
      date: a.received_at, what: a.stage_name || a.stage_code,
      qty: Number(a.accepted_qty || 0), amount: Number(a.wage_amount || 0),
      note: a.employee_name || '',
    }));
  }
  if (label === 'الخامات والمستلزمات') {
    return (ctx.stockMoves || [])
      .filter((m) => m.production_order_id === o.id && !m.reverses_id)
      .map((m) => {
        const qty = Math.abs(Number(m.quantity || 0));
        return {
          date: m.txn_date || m.transaction_date || m.created_at,
          what: m.notes || m.movement || m.txn_type || 'صرف مستلزمات',
          qty, amount: qty * Number(m.unit_cost || 0), note: '',
        };
      });
  }
  if (label === 'الشحن') {
    return (ctx.purchases || []).filter((p) => p.production_order_id === o.id
      && Number(p.shipping || 0) > 0).map((p) => ({
      date: p.purchase_date || p.created_at, what: p.supplier_name || p.code || 'شحنة',
      qty: null, amount: Number(p.shipping || 0), note: p.notes || '',
    }));
  }
  if (label === 'مصروفات مباشرة') {
    return exps.filter((e) => e.production_order_id === o.id && e.status === 'active' && !e.reverses_id).map((e) => ({
      date: e.expense_date || e.created_at, what: e.category || e.description || 'مصروف',
      qty: null, amount: Number(e.amount || 0), note: e.notes || '',
    }));
  }
  if (label === 'نصيب المصروفات العامة') {
    return (ctx.overheadLines || []).map((e) => ({
      date: e.expense_date || e.expense_month,
      what: e.description || e.expense_code || 'مصروف عام',
      qty: Number(e.order_finished || 0),
      amount: Number(e.allocated_amount || 0),
      note: `المصروف الشهري ${amount(e.expense_amount)} · نصيب الأمر ${num(e.order_finished)} من ${num(e.total_finished)} قطعة`,
    }));
  }
  if (label === 'المفوتر') {
    return (ctx.invoices || []).filter((i) => i.order_id === o.id && i.status === 'active').map((i) => ({
      date: i.issued_on || i.invoice_date || i.created_at,
      what: i.code || 'فاتورة', qty: null, amount: Number(i.subtotal || i.total || 0), note: '',
    }));
  }
  return [];
}

function costDetailBlock(label, ctx) {
  const lines = costLines(label, ctx);
  const total = lines.reduce((s, l) => s + l.amount, 0);
  if (!lines.length) {
    return `<div class="card" style="margin-top:12px"><h2 style="margin:0 0 6px">تفاصيل ${esc(label)}</h2>
      <p class="hint" style="margin:0">مفيش سطور مسجّلة على البند ده لسه.</p></div>`;
  }
  return `<div class="card" id="costDetail" style="margin-top:12px">
    <h2 style="margin:0 0 10px">تفاصيل ${esc(label)}</h2>
    ${tbl([
    { label: 'التاريخ', render: (r) => dateAr(r.date) },
    { label: 'البند', render: (r) => `${esc(r.what)}${r.note ? `<div class="hint" style="margin:2px 0 0">${esc(r.note)}</div>` : ''}` },
    { label: 'القطع', num: true, render: (r) => (r.qty == null ? '—' : num(r.qty)) },
    { label: 'المبلغ', num: true, render: (r) => amount(r.amount) },
  ], lines, 'مفيش سطور', null, [[
    '<b>الإجمالي</b>', '', '', `<b>${amount(total)}</b>`,
  ]])}
  </div>`;
}

async function pageOrder(id, tab) {
  loading();
  /* التكلفة مصدرها v_ui_costing اللي محتاج reports.view، ونداء المصروفات
     العامة بيقبل account.view أو reports.view. شرطين منفصلين لأن في مستخدم
     ممكن يقرا سطور التكلفة من غير ما يقدر يقرا الـview نفسه. */
  const canViewCosting = can('reports.view');
  const canViewOverhead = can('account.view') || can('reports.view');
  /* المصروفات والمشتريات محميتين بـexpense.view؛ رئيس العمال والجودة
     والمراجع معندهمش الصلاحية دي، وطلبها كان بيرجّع 42501 ويفشل رسم
     الأمر كله. بنسأل بس اللي المستخدم يقدر يقراه. */
  const canSeeMoney = can('expense.view');
  const requestedTab = tab || 'production';
  const knownTab = ORDER_TABS.some(([key]) => key === requestedTab) ? requestedTab : 'production';
  const activeRequest = knownTab === 'costing' && !canViewCosting ? 'production' : knownTab;
  const needProduction = activeRequest === 'production';
  const needDelivery = activeRequest === 'delivery';
  const needCosting = activeRequest === 'costing';
  const needLog = activeRequest === 'log';
  const needCutting = activeRequest === 'cutting';
  const [orders, stages, bundles, deliveryReady, costing, timeline, deliveries, returns, exps, assigns, invoices, stockMoves, purchases, cutOrders] =
    await Promise.all([
      view('orders', { id }),
      needProduction ? view('order_stages', { order_id: id }) : Promise.resolve([]),
      view('bundles', { order_id: id }),
      needDelivery ? view('delivery_ready', { order_id: id }) : Promise.resolve([]),
      needCosting ? view('costing', { order_id: id }) : Promise.resolve([]),
      needLog ? view('timeline', { order_id: id }) : Promise.resolve([]),
      needDelivery ? table('deliveries', { order_id: id }) : Promise.resolve([]),
      needDelivery ? view('returns', { order_id: id }) : Promise.resolve([]),
      needCosting && canSeeMoney ? view('expenses', { production_order_id: id }) : Promise.resolve([]),
      needCosting ? view('assignments', { order_id: id }) : Promise.resolve([]),
      needCosting ? view('invoices', { order_id: id }) : Promise.resolve([]),
      needCosting ? view('stock_moves', { production_order_id: id }) : Promise.resolve([]),
      needCosting && canSeeMoney ? table('purchases', { production_order_id: id }) : Promise.resolve([]),
      needCutting ? view('cut_orders', { order_id: id }) : Promise.resolve([]),
    ]);
  const o = orders[0] || orders.find((x) => x.id === id);
  if (!o) { app.innerHTML = '<div class="err">الأمر مش موجود</div>'; return; }

  /* سطور التسليم بتتجاب لكل إذن على حدة: مفيش فلتر على مستوى الأمر في
     delivery_lines، وسحب الجدول كله مع كل صفحة كان بيهدّي تحميل الصفحة. */
  const dlvLines = (await Promise.all(
    deliveries.map((d) => table('delivery_lines', { delivery_id: d.id }))
  )).flat();
  deliveries.forEach((d) => {
    d.lines = dlvLines.filter((l) => l.delivery_id === d.id);
  });

  const st = stages.filter((s) => s.order_id === id);
  const tl = timeline.filter((t) => t.order_id === id);
  const cost = costing.find((c) => c.id === id || c.order_id === id) || {};
  const overheadLines = needCosting && canViewOverhead ? await rpc('rpc_order_cost_overhead_lines', { p_order: id }) : [];
  const remaining = Number(o.quantity) - Number(o.cut_quantity);
  const visibleTabs = ORDER_TABS.filter(([k]) => k !== 'costing' || canViewCosting);
  const active = visibleTabs.some(([k]) => k === tab) ? tab : 'production';

  const liveBundles = bundles.filter((b) => b.status !== 'cancelled');
  const readyQty = Number(o.ready_quantity || 0);

  /* مصفوفة القص بتتبني من الشنط: كل شنطة بتعرف لونها ومقاسها وكميتها،
     ومجموعها هو اللي اتقص فعلًا. */
  const cutRows = liveBundles.map((b) => ({
    colour: b.colour || '', size: b.size || '', cut_qty: Number(b.quantity || 0),
  }));
  const hasColour = cutRows.some((r) => r.colour);
  const redeliveredQuantity = (returned) => {
    if (returned.disposition !== 'stock') return 0;
    const returnedAt = returned.created_at ? String(returned.created_at) : String(returned.returned_on || '').slice(0, 10);
    const quantity = deliveries.filter((delivery) => delivery.id !== returned.delivery_id
      && (delivery.created_at ? String(delivery.created_at) > returnedAt
        : String(delivery.delivery_date || delivery.delivered_on || '').slice(0, 10) >= returnedAt.slice(0, 10)))
      .flatMap((delivery) => delivery.lines || [])
      .filter((line) => (line.colour || line.color || '') === (returned.colour || '')
        && (line.size || '') === (returned.size || ''))
      .reduce((sum, line) => sum + Number(line.quantity || 0), 0);
    return Math.min(Number(returned.quantity || 0), quantity);
  };

  /* المباشر جاي من v_order_costing؛ حسابه هنا بيضاعفه. */
  const directExps = Number(cost.direct_expenses || 0);
  const shipping = Number(cost.shipping || 0);
  const overhead = null;

  app.innerHTML = `
    <div class="phead">
      <div>
        <h1>أمر ${esc(o.code)}</h1>
        <p class="sub" style="margin:4px 0 0">${esc(o.customer_name)} · ${esc(o.model_name)}</p>
      </div>
      <div class="phead-acts">
        <a class="btn btn-ghost" href="#orders">رجوع</a>
        ${o.status === 'open' && can('production.order.edit')
      ? `<button class="btn btn-ghost" id="editBtn">تعديل الأمر</button>` : ''}
        ${o.status === 'open' && can('production.order.close')
      ? `<button class="btn btn-ghost" id="closeBtn">إقفال الأمر</button>` : ''}
        ${o.status === 'open' ? `<button class="btn btn-danger" id="cancelBtn">إلغاء الأمر</button>` : ''}
        <button class="btn btn-ghost" id="printOrder">${btnIcon('printer', 'طباعة')}</button>
      </div>
    </div>

    <div class="grid g4" style="margin:14px 0">
      <a class="kpi kpi-link" href="#order/${esc(id)}/production"><div class="lbl">الحالة</div>
        <div class="val" style="font-size:1rem">${chip(o.status)}</div><span class="kpi-link-hint">اضغط للتفاصيل</span></a>
      <a class="kpi kpi-link" href="#order/${esc(id)}/${canViewCosting ? 'costing' : 'production'}"><div class="lbl">سعر التصنيع للقطعة</div>
        <div class="val" style="font-size:1.1rem">${amount(o.piece_price)}</div><span class="kpi-link-hint">اضغط للتفاصيل</span></a>
      <a class="kpi kpi-link" href="#order/${esc(id)}/log"><div class="lbl">تاريخ الأمر</div>
        <div class="val" style="font-size:1rem">${dateAr(o.order_date)}</div><span class="kpi-link-hint">اضغط للتفاصيل</span></a>
      <a class="kpi kpi-link" href="#order/${esc(id)}/delivery"><div class="lbl">ميعاد التسليم</div>
        <div class="val" style="font-size:1rem">${dateAr(o.due_date)}</div><span class="kpi-link-hint">اضغط للتفاصيل</span></a>
    </div>
    ${o.notes ? `<div class="card tight"><span class="hint">ملاحظات: </span>${esc(o.notes)}</div>` : ''}

    <div class="card tight" id="modelPhotoCard" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
        <div>
          <b>صورة الموديل</b>
          <p class="hint" style="margin:2px 0 0" id="modelPhotoHint">
            ${o.model_image_path ? 'الرابط مؤقت — الصورة مش متاحة لغير المسجلين.' : 'مفيش صورة للموديل ده.'}</p>
        </div>
        ${can('production.order.edit') ? `<label class="btn btn-ghost btn-sm" id="oPhotoLabel" for="oPhotoInput">
          ${btnIcon('camera', o.model_image_path ? 'استبدل الصورة' : 'ارفع صورة')}</label>
        <input id="oPhotoInput" type="file" accept="image/jpeg,image/png,image/webp" style="display:none">` : ''}
      </div>
      <div id="modelPhotoBox" style="margin-top:10px"></div>
    </div>

    <div class="tabs" role="tablist">
      ${visibleTabs.map(([k, label]) => `<a role="tab" class="tab${k === active ? ' on' : ''}"
        aria-selected="${k === active}" href="#order/${esc(id)}/${k}">${esc(label)}${
      k === 'bundles' && liveBundles.length ? ` (${num(liveBundles.length)})` : ''}</a>`).join('')}
    </div>

    <div id="tabBody">
      ${active === 'production' ? `
        <h2>الكميات</h2>
        <p class="hint" style="margin:-6px 0 10px">اتقص ${num(o.cut_quantity)} من ${num(o.quantity)}</p>
        ${sizeMatrix(cutRows, hasColour)}

        <h2>مسار التشغيل</h2>
        ${tbl([
      { label: 'المرحلة', render: (r) => `<b>${esc(r.name_ar)}</b>
            ${Number(r.accepted_qty) < Number(r.cut_quantity) && r.due_date
          && daysBetween(r.due_date, todayISO()) > 0
          ? `<div class="chip chip-bad" style="margin-top:4px">متأخر</div>` : ''}` },
      { label: 'المقبول / المقصوص', num: true,
        render: (r) => `<span class="num">${num(r.accepted_qty)}</span> / <span class="num">${num(r.cut_quantity)}</span>` },
      { label: 'المرفوض', num: true, render: (r) => num(r.rejected_qty) },
      { label: 'تحت التشغيل', num: true, render: (r) => num(r.in_flight_qty) },
      { label: 'التقدم', render: (r) => {
        const cut = Number(r.cut_quantity);
        const pct = cut ? Math.round(Number(r.accepted_qty) / cut * 100) : 0;
        return `<div style="display:flex;align-items:center;gap:8px">
              <div class="bar" style="width:64px"><i style="width:${pct}%"></i></div>
              <span class="num">${pct}%</span></div>`;
      } },
      { label: 'الميعاد', render: (r) => dateAr(r.due_date) },
      { label: '', render: (r) => stageAction(r) },
    ], st.filter((s) => s.deps_done || Number(s.accepted_qty) > 0
      || Number(s.in_flight_qty) > 0), 'مفيش مراحل')}

        ${remaining > 0 && o.status === 'open' ? `
          <div id="cutInline"></div>` : ''}
      ` : ''}

      ${active === 'cutting' ? `
        <section class="card">
          <div class="card-head"><h2>أوامر القص المرتبطة بأمر التشغيل</h2></div>
          ${cutOrders.length ? tbl([
            { label: 'كود أمر القص', render: (r) => `<a class="link" href="#cut-order/${esc(r.id)}">${esc(r.code)}</a>` },
            { label: 'تاريخ القص', render: (r) => dateAr(r.cut_date) },
            { label: 'الكمية المسجلة', num: true, render: (r) => num(r.declared_qty) },
            { label: 'الشنط', num: true, render: (r) => num(r.bundle_count) },
            { label: 'إجمالي المقصوص', num: true, render: (r) => num(r.cut_qty) },
            { label: 'الفاقد', num: true, render: (r) => num(r.variance_qty) },
            { label: 'الحالة', render: (r) => {
              const labels = { active: ['مفتوح', 'chip-open'], corrected: ['اتعدّل', 'chip-warn'], cancelled: ['ملغي', 'chip-bad'] };
              const [label, cls] = labels[r.status] || [r.status || '—', 'chip-idle'];
              return `<span class="chip ${cls}">${esc(label)}</span>`;
            } },
          ], cutOrders.filter((cut) => cut.status !== 'cancelled'), 'لسه مفيش أوامر قص للأمر ده. سجل القص من تبويب الإنتاج.') : '<div class="empty">لسه مفيش أوامر قص للأمر ده. سجل القص من تبويب الإنتاج.</div>'}
        </section>
      ` : ''}

      ${active === 'bundles' ? `
        <div class="phead-acts" style="margin-bottom:10px">
          <h2 style="margin:0">الشنط والأكواد</h2>
          <span style="flex:1"></span>
          ${liveBundles.length ? `
            <button class="btn btn-primary btn-sm" id="mergeBundles" hidden>
              دمج المحدد (<span id="mergeCount">0</span>)
            </button>
` : ''}
        </div>
        ${liveBundles.length ? `<p class="hint" style="margin:-4px 0 10px" id="mergeHint" hidden>
          الدمج لشنطتين أو أكتر من نفس اللون والمقاس، ومالهمش شغل.
        </p>` : ''}
        ${bundlesTable(liveBundles, o)}
      ` : ''}

      ${active === 'delivery' ? `
        <h2>البضاعة التامة والتسليم</h2>
        <p class="hint" style="margin:-6px 0 10px">
          جاهز للتسليم ${num(readyQty)} · اتسلّم ${num(o.delivered_quantity)}
        </p>
        <p class="hint" style="margin:-6px 0 10px">
          الجاهز = الكمية المقبولة في آخر مرحلة. المتاح للتسليم = الجاهز − المسلّم + المرتجع المصنف مخزونًا فقط؛ إعادة التشغيل لا تعود للجاهز قبل اعتمادها.
        </p>
        ${deliveryMatrix(o, liveBundles, deliveryReady, deliveries, returns, hasColour)}

        <div style="display:flex;gap:8px;flex-wrap:wrap;margin:14px 0">
          ${readyQty > 0 && can('production.delivery.create') ? '<button class="btn btn-primary" id="deliverBtn">تسليم للعميل</button>' : ''}
          ${Number(o.delivered_quantity) > 0 && can('production.delivery.return')
        ? `<button class="btn btn-ghost" id="returnBtn">${btnIcon('return', 'مرتجع من العميل')}</button>` : ''}
        </div>

        <h2>عمليات التسليم للعميل</h2>
        ${tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'التاريخ', render: (r) => dateAr(r.delivered_on || r.delivery_date) },
        { label: 'ملاحظات', render: (r) => esc(r.notes || '—') },
        { label: '', render: (r) => `<button class="btn btn-ghost btn-sm" data-doc="${esc(r.id)}">${btnIcon('printer', 'طباعة التسليم')}</button>` },
      ], deliveries, 'لسه مفيش تسليم')}

        <h2>مرتجع العميل</h2>
        ${tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'إذن التسليم', render: (r) => esc(r.delivery_code || '—') },
        { label: 'التاريخ', render: (r) => dateAr(r.returned_on) },
        { label: 'اللون', render: (r) => esc(colourAr(r.colour)) },
        { label: 'المقاس', render: (r) => esc(r.size || '—') },
        { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
        { label: 'أعيد تسليمها', num: true, render: (r) => redeliveredQuantity(r) ? num(redeliveredQuantity(r)) : '—' },
        { label: 'السبب', render: (r) => esc(r.reason || '—') },
        { label: 'الحالة', render: (r) => esc(returnDispAr(r.disposition)) },
        { label: 'الأثر المالي', render: (r) => r.disposition === 'rework'
          ? (r.rework_status === 'pending' ? 'لا أثر مالي — بانتظار إعادة المعالجة' : 'لا أثر مالي')
          : r.disposition === 'scrap'
            ? `اعتماد دائن تلقائي: ${money(r.credited_amount || 0)}`
            : `متاح لإعادة التسليم · معتمد دائنًا: ${num(r.credited_quantity || 0)} · متاح للاعتماد: ${num(r.creditable_quantity || 0)}` },
        { label: 'حالة المستند', render: (r) => redeliveredQuantity(r) >= Number(r.quantity || 0) && Number(r.quantity || 0) > 0 ? 'تمت إعادة التسليم' : r.status === 'active' ? 'ساري' : 'ملغي' },
        { label: '', render: (r) => {
          const credit = r.status === 'active' && r.disposition !== 'rework'
            && r.creditable_quantity > 0 && can('customer.creditnote.create')
            ? `<button class="btn btn-primary btn-sm" data-credit-return="${esc(r.return_line_id)}" data-return-id="${esc(r.return_id)}" data-max-credit="${r.creditable_quantity}">اعتماد دائن</button>` : '';
          const rework = r.status === 'active' && r.disposition === 'rework'
            && r.rework_status === 'pending' && can('production.delivery.return')
            ? `<button class="btn btn-ghost btn-sm" data-complete-return-rework="${esc(r.return_line_id)}">اعتماد إعادة المعالجة</button>` : '';
          const activeNotes = Array.isArray(r.active_credit_notes) ? r.active_credit_notes : [];
          const reverseCredits = activeNotes.map((note) => can('customer.creditnote.void')
            ? `<button class="btn btn-ghost btn-sm" data-void-credit-note="${esc(note.id)}">عكس الإشعار ${esc(note.code)}</button>`
            : `<span class="hint">الإشعار ${esc(note.code)} يحتاج صلاحية الإلغاء</span>`).join('');
          const wasRedelivered = Number(r.quantity || 0) > 0
            && redeliveredQuantity(r) >= Number(r.quantity || 0);
          const reverse = r.status === 'active' && !wasRedelivered && (r.return_has_active_credit_note
            ? '<span class="hint">ألغِ الإشعار الدائن أولًا ثم اعكس المرتجع</span>'
            : can('production.delivery.return') ? `<button class="btn btn-danger btn-sm" data-void-return="${esc(r.return_id)}">عكس المرتجع</button>` : '');
          return [credit, rework, reverseCredits, wasRedelivered ? '<span class="chip chip-done">أعيد تسليمها</span>' : reverse].filter(Boolean).join(' ') || '—';
        } },
      ], returns.filter((r) => r.status === 'active'), 'مفيش مرتجعات')}

      ` : ''}

      ${active === 'costing' ? `
        <h2>التكلفة والربحية</h2>
        <p class="hint" style="margin:-6px 0 10px">
          ${o.status === 'open' ? 'مبدئي' : 'نهائي'} · المطلوب ${num(o.quantity)} ·
          مقبول نهائيًا ${num(cost.finished)} · اتسلّم ${num(o.delivered_quantity)} · مرتجع ${num(cost.returned_qty)}
        </p>
        ${tbl([
        { label: '', render: (r) => (COST_DRILL.has(r[0])
          ? `<button class="btn btn-ghost btn-sm cost-drill" data-cost="${esc(r[0])}"
               style="font-weight:700;justify-content:flex-start;text-align:start">${esc(r[0])}</button>`
          : `<b>${esc(r[0])}</b>`) },
        { label: '', num: true, render: (r) => (r[1] == null ? '—' : amount(r[1])) },
        { label: '', render: (r) => `<span class="hint">${esc(r[2])}</span>` },
      ], costingRows(o, cost), 'مفيش بيانات تكلفة')}
        <p class="hint" style="margin-top:10px">
          دوس على أي بند تكلفة عشان تشوف سطوره بالتواريخ.
          المصروفات العامة موزعة شهريًا على الأوامر بنسبة القطع المقبولة في المرحلة النهائية من إجمالي قطع الشهر.
        </p>
        <div id="costDetailMount"></div>
      ` : ''}

      ${active === 'log' ? `
        <h2>التايم لاين</h2>
        ${tbl([
        { label: 'الوقت', render: (r) => esc(tsAr(r.at)) },
        { label: 'الحدث', key: 'description', wrap: true },
        { label: 'بواسطة', render: (r) => esc(r.actor || '—') },
      ], tl, 'مفيش أحداث')}
      ` : ''}
    </div>

    <div id="actionBox" style="margin-top:14px"></div>`;

  const printBtn = $('#printOrder');
  if (printBtn) printBtn.onclick = () => printOrderDoc(o, st, bundles);

  app.querySelectorAll('[data-act]').forEach((b) => {
    b.onclick = () => {
      const stage = b.dataset.stage;
      if (b.dataset.act === 'assign') renderStageAssign(o, stage, bundles);
      else renderStageReceive(o, stage, st, bundles);
    };
  });

  const costCtx = { o, exps, assigns, invoices, stockMoves, purchases, overheadLines };
  app.querySelectorAll('.cost-drill').forEach((b) => {
    b.onclick = () => {
      const mount = $('#costDetailMount');
      if (!mount) return;
      const label = b.dataset.cost;
      mount.innerHTML = costDetailBlock(label, costCtx);
      const card = $('#costDetail');
      if (card) card.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    };
  });

  app.querySelectorAll('[data-editqty]').forEach((b) => {
    b.onclick = async () => {
      if (b.dataset.busy) return;
      const v = await formDialog(`تعديل عدد الشنطة ${b.dataset.code}`, [
        { key: 'quantity', label: 'عدد القطع الصحيح', type: 'number', required: true,
          value: Number(b.dataset.qty),
          hint: `العدد المسجّل ${num(b.dataset.qty)} — عدّله للعدد اللي اتقص فعلًا` },
        { key: 'reason', label: 'سبب التعديل', type: 'text', required: false,
          hint: 'مثلاً: المتر طلع أقل · قطعة زيادة · عدد محسوب غلط' },
      ]);
      if (!v || !v.quantity) return;
      const key = `adjqty-${b.dataset.editqty}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
      b.dataset.busy = '1';
      try {
        const r = await rpc('rpc_adjust_bundle_quantity', {
          p_bundle: b.dataset.editqty, p_quantity: Number(v.quantity),
          p_reason: (v.reason || '').trim() || null, p_key: key,
        });
        if (r.changed) {
          notify(`اتعدّل عدد ${r.bundle}: ${num(r.from)} → ${num(r.to)} قطعة`);
          pageOrder(id, 'bundles');
        } else {
          notify('العدد زي ما هو — مفيش تغيير');
          delete b.dataset.busy;
        }
      } catch (e) { notifyErr(humanError(e)); delete b.dataset.busy; }
    };
  });

  app.querySelectorAll('[data-split]').forEach((b) => {
    b.onclick = async () => {
      if (b.dataset.busy) return;
      const total = Number(b.dataset.qty);
      const v = await formDialog(`تقسيم الشنطة ${b.dataset.code}`, [
        { key: 'quantity', label: 'عدد القطع في الشنطة الجديدة', type: 'number', required: true,
          hint: `الشنطة فيها ${num(total)} قطعة — الباقي هيفضل في ${b.dataset.code}` },
      ]);
      if (!v || !v.quantity) return;
      // One key per confirmation: a retried submit replays instead of splitting twice.
      const key = `split-${b.dataset.split}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
      b.dataset.busy = '1';
      try {
        const r = await rpc('rpc_split_bundle', {
          p_bundle: b.dataset.split, p_quantity: Number(v.quantity), p_key: key,
        });
        notify(`اتقسمت — الشنطة الجديدة ${r.bundle} فيها ${num(r.quantity)} قطعة`);
        pageOrder(id, 'bundles');
      } catch (e) { notifyErr(humanError(e)); } finally { delete b.dataset.busy; }
    };
  });

  /* Selecting bundles reveals «دمج المحدد». The count is the only feedback the
     user needs: it tells them the tick landed and how many rows will collapse
     into one. */
  const mergeBtn = $('#mergeBundles');
  if (mergeBtn) {
    const pickers = [...app.querySelectorAll('.bnd-pick')];
    const syncMerge = () => {
      const picked = pickers.filter((c) => c.checked);
      const count = picked.length;
      $('#mergeCount').textContent = count;
      mergeBtn.hidden = count < 2;
      const hint = $('#mergeHint');
      if (hint) hint.hidden = count < 2;
    };
    pickers.forEach((c) => { c.onchange = syncMerge; });

    mergeBtn.onclick = async () => {
      const picked = pickers.filter((c) => c.checked);
      if (picked.length < 2) return;
      const codes = picked.map((c) => c.dataset.code).join('، ');
      const ok = await confirmDialog({
        title: 'دمج الشنط',
        body: `هتتدمج ${num(picked.length)} شنطة (${esc(codes)}) في شنطة واحدة،
               والأكواد القديمة تتقفل. لازم يكونوا نفس اللون والمقاس ومالهمش شغل.`,
        danger: false,
      });
      if (!ok) return;
      mergeBtn.disabled = true;
      try {
        const r = await rpc('rpc_merge_bundles', { p_bundles: picked.map((c) => c.value) });
        notify(`اتدمجوا في ${r.bundle} — ${num(r.quantity)} قطعة`);
        pageOrder(id, 'bundles');
      } catch (e) {
        notifyErr(humanError(e));
        mergeBtn.disabled = false;
      }
    };
  }

  app.querySelectorAll('[data-credit-return]').forEach((b) => b.onclick = async () => {
    const max = +b.dataset.maxCredit;
    const pickedQty = await formDialog('اعتماد دائن عن مرتجع', [
      { key: 'quantity', label: 'الكمية المعتمدة', type: 'number', required: true,
        value: max, hint: `من ${num(max)} قطعة بسعر التسليم الأصلي` },
    ]);
    if (!pickedQty) return;
    const quantity = +pickedQty.quantity;
    if (!Number.isInteger(quantity) || quantity < 1 || quantity > max) return notifyErr('كمية غير صحيحة');
    if (b.dataset.creditQty != quantity) {
      b.dataset.creditQty = quantity;
      b.dataset.creditKey = 'ret-cn-' + b.dataset.creditReturn + '-' + Date.now();
    }
    b.disabled = true;
    try {
      const r = await rpc('rpc_create_return_credit_note', {
        p_return: b.dataset.returnId, p_lines: [{ return_line_id: b.dataset.creditReturn, quantity }],
        p_reason: 'إشعار دائن عن مرتجع', p_key: b.dataset.creditKey,
      });
      delete b.dataset.creditQty; delete b.dataset.creditKey;
      notify(`إشعار دائن ${money(r.amount)}`); pageOrder(id, 'delivery');
    } catch (e) { b.disabled = false; notifyErr(humanError(e)); }
  });

  app.querySelectorAll('[data-void-credit-note]').forEach((b) => {
    b.onclick = async () => {
      const pickedReason = await formDialog('عكس الإشعار الدائن', [
        { key: 'reason', label: 'سبب العكس', required: true, hint: 'السبب بيتسجل في المستند' },
      ]);
      if (!pickedReason) return;
      const reason = pickedReason.reason || '';
      if (reason.trim().length < 3) { notifyErr('اكتب سبب أوضح — ٣ حروف على الأقل'); return; }
      b.disabled = true;
      try {
        await rpc('rpc_void_credit_note', {
          p_id: b.dataset.voidCreditNote, p_reason: reason.trim(),
          p_key: 'void-return-credit-' + b.dataset.voidCreditNote + '-' + Date.now(),
        });
        notify('تم عكس الإشعار الدائن — تقدر الآن تعكس المرتجع');
        pageOrder(id, 'delivery');
      } catch (e) { b.disabled = false; notifyErr(humanError(e)); }
    };
  });

  app.querySelectorAll('[data-complete-return-rework]').forEach((b) => {
    b.onclick = async () => {
      const pickedNote = await formDialog('اعتماد إعادة المعالجة', [
        { key: 'reason', label: 'ملاحظة الاعتماد', required: true,
          hint: 'الكمية هترجع متاحة لإعادة التسليم بعد الاعتماد' },
      ]);
      if (!pickedNote) return;
      const reason = pickedNote.reason || '';
      if (reason.trim().length < 3) { notifyErr('اكتب ملاحظة أوضح — ٣ حروف على الأقل'); return; }
      b.disabled = true;
      try {
        await rpc('rpc_complete_customer_return_rework', {
          p_return_line: b.dataset.completeReturnRework,
          p_reason: reason.trim(),
          p_key: 'return-rework-done-' + b.dataset.completeReturnRework + '-' + Date.now(),
        });
        notify('تم اعتماد إعادة المعالجة وأصبحت الكمية متاحة لإعادة التسليم');
        pageOrder(id, 'delivery');
      } catch (e) { b.disabled = false; notifyErr(humanError(e)); }
    };
  });

  app.querySelectorAll('[data-void-return]').forEach((b) => {
    b.onclick = async () => {
      const pickedReason = await formDialog('عكس المرتجع', [
        { key: 'reason', label: 'سبب العكس', required: true,
          hint: 'عكس المرتجع بيلغي أثره — والإشعار الدائن المرتبط لازم يتلغي الأول' },
      ]);
      if (!pickedReason) return;
      const reason = pickedReason.reason || '';
      if (reason.trim().length < 3) { notifyErr('اكتب سبب أوضح — ٣ حروف على الأقل'); return; }
      b.disabled = true;
      try {
        await rpc('rpc_void_customer_return', {
          p_id: b.dataset.voidReturn, p_reason: reason.trim(),
          p_key: 'void-' + b.dataset.voidReturn + '-' + Date.now(),
        });
        notify('تم عكس المرتجع');
        pageOrder(id, 'delivery');
      } catch (e) {
        b.disabled = false;
        notifyErr(humanError(e));
      }
    };
  });
  app.querySelectorAll('[data-doc]').forEach((b) => {
    b.onclick = async () => {
      const d = deliveries.find((x) => x.id === b.dataset.doc);
      const lines = await table('delivery_lines', { delivery_id: d.id });
      printDeliveryDoc(o, d, lines);
    };
  });

  const cb = $('#cancelBtn');
  if (cb) cb.onclick = async () => {
    const v = await formDialog('إلغاء أمر التشغيل', [
      { key: 'why', label: 'سبب الإلغاء', required: true,
        hint: 'السبب بيتسجل في سجل التعديلات — اكتب حاجة تفرّق بيها الأمر بعدين' },
    ]);
    if (!v || !v.why) return;
    try { await rpc('rpc_cancel_production_order', { p_id: o.id, p_reason: v.why }); pageOrder(id); }
    catch (e) { notifyErr(humanError(e)); }
  };

  const closeBtn = $('#closeBtn');
  if (closeBtn) closeBtn.onclick = () => withBusy(closeBtn, 'بيقفل…', async () => {
    try {
      await rpc('rpc_close_production_order', { p_id: o.id });
      notify('الأمر اتقفل');
      pageOrder(id, 'costing');
    } catch (e) { notifyErr(humanError(e)); }
  });

  /* التعديل متاح طول ما الأمر مفتوح، حتى لو الكمية نزلت تحت اللي اتقص:
     غلطة القصة بتحصل فعلاً والتصحيح لازم يكون ممكن. */
  const editBtn = $('#editBtn');
  if (editBtn) editBtn.onclick = async () => {
    const v = await formDialog('تعديل الأمر — ' + o.code, [
      { key: 'quantity', label: 'الكمية المطلوبة', value: String(o.quantity), type: 'number',
        hint: `اتقص ${num(o.cut_quantity)} من ${num(o.quantity)} — تقدر تصحح الكمية حتى لو أقل` },
      { key: 'piece_price', label: 'سعر التصنيع للقطعة', value: String(o.piece_price), type: 'number' },
      { key: 'model', label: 'الموديل', value: o.model_name || '' },
      { key: 'order_date', label: 'تاريخ الأمر', value: (o.order_date || '').slice(0, 10), type: 'dmy' },
      { key: 'due_date', label: 'ميعاد التسليم', value: (o.due_date || '').slice(0, 10), type: 'dmy' },
      { key: 'notes', label: 'ملاحظات', value: o.notes || '', type: 'textarea' },
    ]);
    if (!v) return;
    try {
      await rpc('rpc_update_order', {
        p_id: o.id,
        p_quantity: v.quantity === '' ? null : Number(v.quantity),
        p_piece_price: v.piece_price === '' ? null : Number(v.piece_price),
        p_model: v.model || null,
        p_order_date: v.order_date || null,
        p_due_date: v.due_date || null,
        p_notes: v.notes || null,
      });
      notify('الأمر اتعدل');
      pageOrder(id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  if ($('#cutInline')) renderCutForm(o, remaining, $('#cutInline'));

  /* الصورة بتتعرض برابط موقّع بيخلص بعد ٥ دقايق، فمفيش رابط دائم يتسرّب. */
  const showModelPhoto = async () => {
    const box = $('#modelPhotoBox');
    if (!box) return;
    if (!o.model_image_path) { box.innerHTML = ''; return; }
    try {
      const url = await OB.signedOrderImageUrl(o.model_image_path);
      const removeControl = can('production.order.edit')
        ? '<button class="btn btn-danger btn-sm" id="oPhotoRemove" type="button" title="إزالة الصورة" aria-label="إزالة الصورة" style="width:24px;height:24px;min-width:24px;padding:0;display:inline-grid;place-items:center"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h18M8 6V4h8v2m3 0-1 14H6L5 6m4 4v6m6-6v6"/></svg></button>' : '';
      box.innerHTML = `<div class="stack-sm">${url
        ? `<button type="button" class="model-photo-trigger" data-photo-preview data-photo-path="${esc(o.model_image_path)}" aria-label="تكبير صورة الموديل">
             <img class="model-photo-thumb" alt="موديل ${esc(o.model_name || o.code)}" src="${esc(url)}" loading="lazy" decoding="async"></button>`
        : '<div class="hint">مش قادر أعرض الصورة</div>'}${removeControl}</div>`;
    } catch (e) {
      box.innerHTML = '<div class="hint">مش قادر أعرض الصورة</div>';
    }
  };
  await showModelPhoto();

  const photoRemoveBtn = $('#oPhotoRemove');
  if (photoRemoveBtn) photoRemoveBtn.onclick = async () => {
    if (!confirm('تأكيد إزالة صورة الموديل من أمر التشغيل؟')) return;
    const oldPath = o.model_image_path;
    photoRemoveBtn.disabled = true;
    try {
      await rpc('rpc_set_order_model_image', {
        p_order: o.id, p_path: null, p_key: 'model-remove-' + o.id + '-' + Date.now(),
      });
      try {
        await OB.removeOrderModelImage(oldPath);
        notify('تمت إزالة صورة الموديل');
      } catch (cleanupError) {
        notifyErr('تم فصل الصورة عن الأمر، لكن تعذر حذف الملف من التخزين. يلزم تنظيفه لاحقًا.');
      }
      pageOrder(id, active);
    } catch (e) {
      photoRemoveBtn.disabled = false;
      notifyErr(humanError(e));
    }
  };

  const photoInput = $('#oPhotoInput');
  if (photoInput) photoInput.onchange = async () => {
    const f = photoInput.files && photoInput.files[0];
    if (!f) return;
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(f.type)) { notifyErr('نوع الصورة لازم يكون JPG أو PNG أو WebP'); return; }
    const hint = $('#modelPhotoHint');
    if (hint) hint.textContent = 'بيرفع الصورة… استنى شوية';
    try {
      let oldImageCleanupFailed = false;
      await withBusy($('#oPhotoLabel'), 'بيرفع…', async () => {
        const oldPath = o.model_image_path;
        const path = await OB.uploadOrderModelImage(f, o.code);
        try {
          await rpc('rpc_set_order_model_image', {
            p_order: o.id, p_path: path, p_key: 'model-upload-' + o.id + '-' + Date.now(),
          });
        } catch (saveError) {
          try { await OB.removeOrderModelImage(path); } catch (cleanupError) {}
          throw saveError;
        }
        if (oldPath && oldPath !== path) {
          try { await OB.removeOrderModelImage(oldPath); }
          catch (cleanupError) { oldImageCleanupFailed = true; }
        }
      });
      notify(oldImageCleanupFailed ? 'اتحفظت الصورة الجديدة، لكن تعذر حذف النسخة القديمة من التخزين.' : 'اتحفظت صورة الموديل');
      pageOrder(id, active);
    } catch (e) {
      if (hint) hint.textContent = humanError(e);
      notifyErr(humanError(e));
      photoInput.value = '';
    }
  };

  const delBtn = $('#deliverBtn');
  if (delBtn) delBtn.onclick = () => renderDeliveryForm(o, deliveryReady, dlvLines, returns);

  const retBtn = $('#returnBtn');
  if (retBtn) retBtn.onclick = () => renderReturnForm(o, bundles, deliveries, dlvLines, returns);
}

/* Customer returns come back per colour/size, so the form lists the pairs that
   were actually delivered on this order. */
function renderReturnForm(order, bundles, deliveries = [], deliveryLines = [], returns = []) {
  const box = $('#actionBox');
  const pairs = [];
  deliveryLines.filter((line) => !line.legacy_unallocated).forEach((line) => {
    const delivery = deliveries.find((d) => d.id === line.delivery_id) || {};
    const alreadyReturned = returns.filter((r) => r.status === 'active'
      && r.delivery_line_id === line.id)
      .reduce((sum, r) => sum + Number(r.quantity || 0), 0);
    const available = Number(line.quantity || 0) - alreadyReturned;
    if (available > 0) pairs.push({
      key: line.id, delivery_id: line.delivery_id, delivery_code: delivery.code,
      delivery_line_id: line.id, colour: line.colour || line.color || '',
      size: line.size || '', available,
    });
  });

  if (!pairs.length) {
    const legacy = deliveryLines.some((line) => line.legacy_unallocated);
    box.innerHTML = '<div class="card"><h2>مرتجع من العميل</h2><div class="empty">'
      + (legacy
        ? 'أذون التسليم القديمة غير موزعة على اللون والمقاس؛ لا يمكن تسجيل مرتجع عليها قبل تخصيصها ومراجعتها.'
        : 'لا توجد كمية متبقية للمرتجع على أذون التسليم الحالية.')
      + '</div></div>';
    return;
  }

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">مرتجع من العميل</h2>
      <div class="grid g4">
        <div><label class="label">اللون / المقاس</label>
          <select id="rtPair">${pairs.map((p, i) =>
            `<option value="${i}">${esc(p.delivery_code || 'إذن')} · ${esc(colourAr(p.colour))} · مقاس ${esc(p.size || '—')} · متبقي ${num(p.available)}</option>`).join('')}</select></div>
        <div><label class="label">الكمية</label>
          <input id="rtQty" class="input" type="number" min="1" step="1" value="1"></div>
        <div><label class="label">السبب</label>
          <input id="rtReason" class="input" placeholder="مقاس غلط"></div>
        <div><label class="label">التصرف</label>
          <select id="rtDisp">
            <option value="rework">إعادة تشغيل (بإنتظار إعادة المعالجة)</option>
            <option value="stock">إرجاع للمخزن (متاح لإعادة التسليم)</option>
            <option value="scrap" ${can('customer.creditnote.create') ? '' : 'disabled'}>إعدام (لا يصلح)${can('customer.creditnote.create') ? '' : ' — يتطلب صلاحية اعتماد دائن'}</option>
          </select></div>
      </div>
      <p class="hint" style="margin-top:10px">إعادة التشغيل: لا تؤثر على حساب العميل وتظل معلّقة حتى اعتماد إعادة المعالجة. إرجاع للمخزن: تصبح الكمية متاحة لإعادة التسليم، ويمكن اعتماد إشعار دائن لها بشكل منفصل. الإعدام: ينشئ إشعارًا دائنًا تلقائيًا بقيمة سعر القطعة المثبت في إذن التسليم الأصلي.</p>
      <div style="display:flex;gap:8px;margin-top:12px">
        <button class="btn btn-primary" id="rtGo">تسجيل المرتجع</button>
        <button class="btn btn-ghost" id="rtCancel">إلغاء</button>
      </div>
    </div>`;

  $('#rtCancel').onclick = () => { box.innerHTML = ''; };
  // Keep one key for this form instance. If the server commits but the response
  // is lost, retrying the same payload replays the saved result instead of
  // creating a second return document.
  const returnRequestKey = 'ret-' + order.id + '-'
    + (crypto.randomUUID ? crypto.randomUUID() : Date.now());
  $('#rtGo').onclick = async () => {
    const submit = $('#rtGo');
    if (!submit || submit.disabled) return;
    const qty = Number($('#rtQty').value || 0);
    if (!qty || qty <= 0) { notifyErr('اكتب كمية صحيحة'); return; }
    const picked = pairs[Number($('#rtPair').value)];
    const reason = $('#rtReason').value.trim();
    if (!picked || !Number.isInteger(qty) || qty <= 0 || qty > picked.available) {
      notifyErr('الكمية لازم تكون رقم صحيح ولا تتجاوز المتبقي من إذن التسليم'); return;
    }
    if (reason.length < 2) { notifyErr('اكتب سبب المرتجع'); return; }

    submit.disabled = true;
    submit.textContent = 'جارٍ التسجيل...';
    try {
      const returnResult = await rpc('rpc_create_customer_return', {
        p_delivery: picked.delivery_id,
        p_lines: [{
          delivery_line_id: picked.delivery_line_id,
          quantity: qty, reason, disposition: $('#rtDisp').value,
        }],
        p_date: todayISO(),
        p_notes: null,
        p_key: returnRequestKey,
      });
      const autoCredit = returnResult && returnResult.automatic_credit_note;
      notify(autoCredit
        ? `تم تسجيل المرتجع وإنشاء إشعار دائن ${autoCredit.code || ''} بقيمة ${money(autoCredit.amount)}`
        : 'تم تسجيل المرتجع');
      pageOrder(order.id, 'delivery');
    } catch (e) {
      if (submit.isConnected) {
        submit.disabled = false;
        submit.textContent = 'تسجيل المرتجع';
      }
      notifyErr(humanError(e));
    }
  };
}

/* ------------------------------------------------------------------ تسليم/استلام من شاشة الأمر */
/* A stage is handed over bundle by bundle; the dialog lists only the bundles that
   can actually start this stage right now. */
async function renderStageAssign(order, stage, bundles) {
  const box = $('#actionBox');
  const workers = (await view('workers')).filter((w) => w.kind === 'worker' && w.is_active);
  const queue = await view('bundle_queue', { order_id: order.id });
  // The queue has one row per (bundle, stage); keep one row per bundle here.
  const ready = queue.filter((q) => q.stage_code === stage && q.deps_done
    && !q.stage_done && !q.open_assignment)
    .filter((q, i, all) => all.findIndex((x) => x.bundle_id === q.bundle_id) === i);

  if (!ready.length) {
    box.innerHTML = `<div class="card"><div class="empty">مفيش شنط جاهزة للمرحلة دي دلوقتي</div></div>`;
    return;
  }

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">تسليم ${esc(stageAr(stage))}</h2>
      <div class="grid g2">
        <div><label class="label">الشنطة</label>
          <select id="sBundle">${ready.map((q) => `<option value="${esc(q.bundle_id)}">${
            esc(bundleLabel(q))}</option>`).join('')}</select></div>
        <div><label class="label">الصنايعي</label>
          <select id="sEmp">${workers.map((w) => `<option value="${esc(w.id)}">${
            esc(w.name + (w.job_title ? ' — ' + w.job_title : ''))}</option>`).join('')}</select></div>
      </div>
      <div style="margin-top:12px">
        <label class="label" for="sRate">سعر القطعة (ج.م)</label>
        <input id="sRate" class="input" type="number" min="0" step="0.01"
          value="${esc(String(ready[0].rate ?? ''))}">
        <div class="hint">سعر الخطة الافتراضي — عدّله للسعر المتفق عليه مع الصنايعي ده. التعديل يسري على التسليم ده بس.</div>
      </div>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="sGo">سلّم</button>
        <button class="btn btn-ghost" id="sCancel">إلغاء</button>
      </div>
    </div>`;

  $('#sCancel').onclick = () => { box.innerHTML = ''; };
  $('#sGo').onclick = async () => {
    const picked = ready.find((q) => q.bundle_id === $('#sBundle').value);
    const rawRate = $('#sRate').value.trim();
    try {
      await rpc('rpc_assign_bundle', {
        p_code: picked ? picked.code : $('#sBundle').value,
        p_stage: stage, p_employee: $('#sEmp').value,
        p_rate: rawRate === '' ? null : Number(rawRate),
      });
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* Receiving what came back. Rejected pieces need a reason, so the form asks. */
async function renderStageReceive(order, stage, stages, bundles) {
  const box = $('#actionBox');
  const rows = await view('bundle_queue', { order_id: order.id });
  const out = rows.filter((q) => q.stage_code === stage && q.open_assignment);
  if (!out.length) {
    box.innerHTML = `<div class="card"><div class="empty">مفيش شغل خارج للمرحلة دي</div></div>`;
    return;
  }

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">استلام ${esc(stageAr(stage))}</h2>
      <div class="grid g2">
        <div><label class="label">الشنطة</label>
          <select id="rPick">${out.map((q) => `<option value="${esc(q.open_assignment_id)}">${
            esc(bundleLabel(q) + ' مع ' + (q.current_holder || '—'))}</option>`).join('')}</select></div>
        <div><label class="label">الكمية المسلّمة</label>
          <input id="rQtyShow" class="input" disabled value="${num(out[0].quantity)}"></div>
      </div>
      <div class="grid g3" style="margin-top:12px">
        <div><label class="label">المقبول</label><input id="rAcc" class="input" type="number" min="0"></div>
        <div><label class="label">المرفوض</label><input id="rRej" class="input" type="number" min="0" value="0"></div>
        <div><label class="label">الإعادة</label><input id="rRew" class="input" type="number" min="0" value="0"></div>
      </div>
      <div style="margin-top:10px"><label class="label">سبب الرفض</label>
        <input id="rWhy" class="input" placeholder="خياطة، قص، بقعة…"></div>
      <p class="hint" id="rSum" style="margin:10px 0 0"></p>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="rGo">استلام الشغل</button>
        <button class="btn btn-ghost" id="rCancel">إلغاء</button>
      </div>
    </div>`;

  const picked = () => out.find((q) => q.open_assignment_id === $('#rPick').value) || out[0];
  const qtyOf = () => Number(picked().quantity);

  const reset = () => {
    $('#rQtyShow').value = num(qtyOf());
    $('#rAcc').value = qtyOf();
    $('#rRej').value = 0; $('#rRew').value = 0; $('#rWhy').value = '';
    sum();
  };
  const sum = () => {
    const a = Number($('#rAcc').value || 0), r = Number($('#rRej').value || 0), w = Number($('#rRew').value || 0);
    const t = a + r + w;
    const el = $('#rSum');
    el.textContent = `المجموع ${num(t)} من ${num(qtyOf())}` + (t === qtyOf() ? ' ✓' : ' — لازم يساوي الكمية');
    el.style.color = t === qtyOf() ? 'var(--good)' : 'var(--bad)';
  };

  ['#rAcc', '#rRej', '#rRew'].forEach((s) => { $(s).oninput = sum; });
  $('#rPick').onchange = reset;
  $('#rCancel').onclick = () => { box.innerHTML = ''; };
  reset();

  $('#rGo').onclick = async () => {
    try {
      await rpc('rpc_receive_work', {
        p_assignment: $('#rPick').value,
        p_accepted: Number($('#rAcc').value || 0),
        p_rejected: Number($('#rRej').value || 0),
        p_rework: Number($('#rRew').value || 0),
        p_reject_reasons: Number($('#rRej').value || 0) > 0
          ? [{ reason_code: $('#rWhy').value.trim(), qty: Number($('#rRej').value || 0) }]
          : [],
      });
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ------------------------------------------------------------------ القص */
/* Two ways to cut: by size alone, or by colour × size. The operator writes the
   count once per colour (عدد اللون) or once per size (عدد المقاس), and the grid
   shows exactly which bundles will come out before anything is saved. */
function renderCutForm(order, remaining, container) {
  const box = container || $('#actionBox');
  let mode = 'size';            // 'size' = بالمقاسات فقط، 'colour' = مقاسات وألوان
  let sizes = [];
  let colours = [];
  const qty = {};               // "colour||size" → number

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">قص وعمل شنط</h2>
      <p class="hint">الباقي من الأمر <b>${num(remaining)}</b> قطعة · اكتب المقاسات والألوان واضغط تطبيق</p>

      <div style="display:flex;gap:6px;margin:12px 0">
        <button class="btn btn-sm" id="mSize">بالمقاسات فقط</button>
        <button class="btn btn-sm" id="mColour">بالمقاسات والألوان</button>
      </div>

      <div class="grid g2">
        <div>
          <label class="label">المقاسات</label>
          <div style="display:flex;gap:6px">
            <input id="cSizes" class="input" placeholder="M, L, XL">
            <button class="btn btn-ghost" id="cApplySizes">تطبيق</button>
          </div>
          <p class="hint" style="margin:4px 0 0">مثلاً: M, L, XL أو 38, 40, 42</p>
        </div>
        <div id="cColourWrap">
          <label class="label">الألوان</label>
          <div style="display:flex;gap:6px">
            <input id="cColours" class="input" placeholder="أبيض، كحلي">
            <button class="btn btn-ghost" id="cApplyColours">تطبيق</button>
          </div>
          <p class="hint" style="margin:4px 0 0">مثلاً: أبيض، أزرق فاتح، كحلي</p>
        </div>
      </div>

      <div class="grid g3" style="margin-top:12px">
        <div><label class="label">عدد اللون</label>
          <input id="cPerColour" class="input" type="number" min="0" value="0">
          <p class="hint" style="margin:4px 0 0">عدد القطع لكل لون</p></div>
        <div><label class="label">عدد المقاس</label>
          <input id="cPerSize" class="input" type="number" min="0" value="0">
          <p class="hint" style="margin:4px 0 0">عدد القطع لكل مقاس</p></div>
        <div><label class="label">قطع في الشنطة</label>
          <input id="cBundle" class="input" type="number" min="1" value="40"></div>
        <div><label class="label">العدد اللي اتقص</label>
          <input id="cDeclared" class="input" type="number" min="0" placeholder="لو فاضي = مجموع الشنط">
          <p class="hint" style="margin:4px 0 0">الفرق بينه وبين الشنط هو الفاقد</p></div>
      </div>

      <div id="cGrid" style="margin-top:14px"></div>

      <div style="margin-top:14px;display:flex;gap:8px;align-items:center;flex-wrap:wrap">
        <button class="btn btn-primary" id="cGo">قص وعمل الشنط</button>
        <span class="hint" id="cSum"></span>
      </div>
    </div>`;

  const perColour = () => Number($('#cPerColour').value || 0);
  const perSize = () => Number($('#cPerSize').value || 0);

  const paintMode = () => {
    const byColour = mode === 'colour';
    $('#mSize').className = 'btn btn-sm ' + (byColour ? 'btn-ghost' : 'btn-primary');
    $('#mColour').className = 'btn btn-sm ' + (byColour ? 'btn-primary' : 'btn-ghost');
    $('#cColourWrap').style.display = byColour ? '' : 'none';
    $('#cPerColour').disabled = !byColour;
    $('#cPerSize').disabled = byColour;
    $('#cPerColour').style.opacity = byColour ? 1 : .45;
    $('#cPerSize').style.opacity = byColour ? .45 : 1;
    if (!byColour) colours = [''];
    draw();
  };

  /* Apply must rebuild the grid: its rows only exist once `sizes` is set, so
     writing into `qty` alone left the operator staring at "اكتب المقاسات". */
  const fill = () => {
    const v = mode === 'colour' ? perColour() : perSize();
    if (v) {
      if (mode === 'colour') {
        colours.forEach((c) => sizes.forEach((s) => { qty[c + '||' + s] = v; }));
      } else {
        sizes.forEach((s) => { qty['||' + s] = v; });
      }
    }
    draw();
  };

  const sync = () => {
    box.querySelectorAll('.qCell').forEach((inp) => {
      const k = inp.dataset.c + '||' + inp.dataset.s;
      inp.value = qty[k] || 0;
    });
    if (mode === 'colour') {
      box.querySelectorAll('tr[data-row]').forEach((tr) => {
        const c = tr.dataset.row;
        const t = sizes.reduce((u, s) => u + Number(qty[c + '||' + s] || 0), 0);
        tr.querySelector('.rowTotal').textContent = num(t);
      });
    } else {
      const grand = box.querySelector('.sizeGrand');
      if (grand) {
        grand.textContent = num(
          sizes.reduce((t, s) => t + Number(qty['||' + s] || 0), 0));
      }
    }
    updateSum();
  };

  function draw() {
    if (!sizes.length) {
      $('#cGrid').innerHTML = '<div class="empty">اكتب المقاسات واضغط تطبيق</div>';
      $('#cSum').textContent = '';
      return;
    }

    if (mode === 'size') {
      // One row per size: the operator reads a size and writes its count.
      const body = sizes.map((s) => `<tr>
          <td><b>${esc(s)}</b></td>
          <td class="num"><input class="input qCell" data-c="" data-s="${esc(s)}" type="number"
            min="0" value="${qty['||' + s] || 0}" style="width:96px;text-align:center"></td>
        </tr>`).join('');
      const grand = sizes.reduce((t, s) => t + Number(qty['||' + s] || 0), 0);
      $('#cGrid').innerHTML = `<div class="tbl-wrap"><table class="rtable">
        <thead><tr><th>المقاس</th><th class="th-num">عدد المقاس</th></tr></thead>
        <tbody>${body}
          <tr style="background:var(--bg-soft)"><td><b>الإجمالي</b></td>
            <td class="num"><b class="sizeGrand">${num(grand)}</b></td></tr>
        </tbody></table></div>`;
    } else {
      const head = `<thead><tr><th>اللون</th>
          ${sizes.map((s) => `<th class="th-num">${esc(s)}</th>`).join('')}
          <th class="th-num">الإجمالي</th></tr></thead>`;
      const body = colours.map((c) => {
        const cells = sizes.map((s) => `<td class="num">
            <input class="input qCell" data-c="${esc(c)}" data-s="${esc(s)}" type="number"
              min="0" value="${qty[c + '||' + s] || 0}" style="width:82px;text-align:center">
          </td>`).join('');
        const total = sizes.reduce((t, s) => t + Number(qty[c + '||' + s] || 0), 0);
        return `<tr data-row="${esc(c)}"><td>${esc(c)}</td>${cells}
          <td class="num"><b class="rowTotal">${num(total)}</b></td></tr>`;
      }).join('');
      $('#cGrid').innerHTML = `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}</tbody></table></div>`;
    }

    box.querySelectorAll('.qCell').forEach((inp) => {
      inp.oninput = () => {
        qty[inp.dataset.c + '||' + inp.dataset.s] = Number(inp.value || 0);
        sync();
      };
    });
    sync();
  }

  function updateSum() {
    const rows = mode === 'colour' ? colours : [''];
    const total = rows.reduce((t, c) => t + sizes.reduce((u, s) => u + Number(qty[c + '||' + s] || 0), 0), 0);
    const per = Number($('#cBundle').value || 40);
    const bundles = total ? Math.ceil(total / per) : 0;
    const over = total > remaining;
      /* Size-only mode repeats the grid as text: the split is what he checks. */
    const perSizeLine = (mode === 'size' && total)
      ? sizes.map((s) => {
        const n = Number(qty['||' + s] || 0);
        return `${esc(s)}: <b>${num(n)}</b>`;
      }).join(' · ')
      : '';
    $('#cSum').innerHTML = total
      ? `${perSizeLine ? `${perSizeLine} — ` : ''}الإجمالي <b>${num(total)}</b> قطعة · حوالي <b>${num(bundles)}</b> شنطة`
        + (over ? ` — <span style="color:var(--bad)">أكبر من الباقي (${num(remaining)})</span>` : '')
      : '';
  }

  const parseList = (v) => v.split(/[,،\n]/).map((x) => x.trim()).filter(Boolean);

  $('#mSize').onclick = () => { mode = 'size'; paintMode(); };
  $('#mColour').onclick = () => { mode = 'colour'; paintMode(); };
  $('#cApplySizes').onclick = () => {
    sizes = parseList($('#cSizes').value);
    if (!sizes.length) { notifyErr('اكتب المقاسات'); return; }
    Object.keys(qty).forEach((k) => { if (!sizes.includes(k.split('||')[1])) delete qty[k]; });
    fill();
  };
  $('#cApplyColours').onclick = () => {
    colours = parseList($('#cColours').value);
    if (!colours.length) { notifyErr('اكتب الألوان'); return; }
    fill();
  };
  /* Redraw on `change`, not on every keystroke: the redraw replaces the input
     the operator is typing in. */
  $('#cPerColour').onchange = () => { if (mode === 'colour') fill(); };
  $('#cPerSize').onchange = () => { if (mode === 'size') fill(); };
  $('#cBundle').oninput = updateSum;

  $('#cGo').onclick = async () => {
    const rows = mode === 'colour' ? colours : [''];
    const lines = [];
    rows.forEach((c) => sizes.forEach((s) => {
      const q = Number(qty[c + '||' + s] || 0);
      if (q > 0) lines.push({ colour: c, size: s, quantity: q });
    }));
    if (!lines.length) { notifyErr('اكتب الكميات في الجدول'); return; }
    const per = Math.max(1, Number($('#cBundle').value || 40));
    /* v2 takes explicit bundles rather than a size/colour grid plus a bundle size,
       so the split happens here: each grid cell is cut into ceil(qty/per) bundles.
       The remainder rides on the last bundle of the cell. The size travels with
       the bundle — the old program cut by size and colour, and the cutting table
       on the order screen is built from the bundles. */
    const bundles = [];
    lines.forEach((l) => {
      let left = l.quantity;
      while (left > 0) {
        const take = Math.min(per, left);
        bundles.push({ quantity: take, color: l.colour || null, size: l.size || null });
        left -= take;
      }
    });
    try {
      const declared = Number($('#cDeclared').value || 0) || null;
      const r = await rpc('rpc_execute_cutting', {
        p_order: order.id, p_bundles: bundles, p_declared_qty: declared,
      });
      notify(`اتعمل ${r.bundles} شنطة و ${num(r.pieces)} قطعة — أمر قص ${r.cut_order}`);
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  paintMode();
}

function renderDeliveryForm(order, deliveryReady, deliveryLines = [], returns = []) {
  const box = $('#actionBox');
  const legacy = deliveryLines.some((l) => l.legacy_unallocated);
  const byGroup = {};
  // Read accepted pieces from the final-stage receipt view; bundle status is only open/in_progress/done.
  deliveryReady.forEach((b) => {
    const colour = b.colour || b.color || '';
    const k = colour + '|' + b.size;
    byGroup[k] = byGroup[k] || { colour, size: b.size, qty: 0, label: colourAr(colour) };
    byGroup[k].qty += Number(b.ready_quantity || 0);
  });
  const groups = Object.values(byGroup).map((g) => {
    const delivered = deliveryLines.filter((l) => !l.legacy_unallocated
      && (l.colour || l.color || '') === g.colour && l.size === g.size)
      .reduce((sum, l) => sum + Number(l.quantity || 0), 0);
    const returnedStock = returns.filter((r) => r.status === 'active' && r.disposition === 'stock'
      && (r.colour || '') === g.colour && r.size === g.size)
      .reduce((sum, r) => sum + Number(r.quantity || 0), 0);
    return { ...g, qty: Math.max(0, g.qty - delivered + returnedStock) };
  }).filter((g) => g.qty > 0)
    .sort((a, b) => (a.colour || '').localeCompare(b.colour || '', 'ar') || sizeCmp(a.size, b.size));
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">تسليم للعميل</h2>
      <p class="hint">المتاح للتسليم: <b>${num(order.ready_quantity)}</b> قطعة</p>
      ${legacy ? '<div class="notice notice-warn">يوجد إذن تسليم قديم غير موزع على اللون والمقاس. راجع تخصيصه قبل إنشاء إذن جديد.</div>' : ''}
      ${groups.length ? `<div class="tbl-wrap" style="margin-top:10px"><table class="rtable">
        <thead><tr><th>اللون</th><th>المقاس</th><th class="th-num">المتاح</th><th class="th-num">الكمية</th></tr></thead>
        <tbody>${groups.map((g, i) => `<tr>
          <td>${esc(g.label)}</td><td>${esc(g.size)}</td><td class="num">${num(g.qty)}</td>
          <td class="num"><input class="input d-qty" data-i="${i}" type="number" min="0" value="${num(g.qty)}" style="max-width:110px"></td>
        </tr>`).join('')}</tbody></table></div>` : '<div class="empty">مفيش شنط جاهزة</div>'}
      <div style="margin-top:12px"><label class="label">ملاحظات</label><input id="dNotes" class="input"></div>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="dGo" ${legacy || !groups.length ? 'disabled' : ''}>تأكيد التسليم</button>
        <button class="btn btn-ghost" id="dCancel">إلغاء</button>
      </div>
    </div>`;

  $('#dCancel').onclick = () => { box.innerHTML = ''; };
  $('#dGo').onclick = async () => {
    const lines = [];
    box.querySelectorAll('.d-qty').forEach((inp) => {
      const q = Number(inp.value || 0);
      if (q > 0) {
        const g = groups[Number(inp.dataset.i)];
        lines.push({ colour: g.colour, size: g.size, quantity: q });
      }
    });
    if (!lines.length) { notifyErr('اكتب كمية واحدة على الأقل'); return; }
    try {
      const btn = $('#dGo');
      btn.disabled = true;
      const r = await rpc('rpc_create_delivery_lines', {
        p_order: order.id, p_lines: lines,
        p_notes: $('#dNotes').value.trim() || null,
        p_key: 'dlv-' + order.id + '-' + (crypto.randomUUID ? crypto.randomUUID() : Date.now()),
      });
      notify('تم التسليم للعميل ' + (r.code || ''));
      // لا تفتح نافذة طباعة تلقائيًا بعد التسليم؛ طباعة الباركود من أمر القص.
      pageOrder(order.id);
    } catch (e) {
      const btn = $('#dGo');
      if (btn) btn.disabled = false;
      notifyErr(humanError(e));
    }
  };
}

/* ---------------------------------------------------------------- مستندات */
function printOrderDoc(o, stages, bundles) {
  printDoc(`أمر تشغيل ${o.code}`, `
    ${docHeader('أمر تشغيل', o.code)}
    <div class="party">
      <div><b>العميل</b>${esc(o.customer_name)}</div>
      <div><b>الموديل</b>${esc(o.model_name)}</div>
      <div><b>الكمية</b>${num(o.quantity)} قطعة</div>
      <div><b>سعر القطعة</b>${money(o.piece_price)}</div>
      <div><b>ميعاد التسليم</b>${dateAr(o.due_date)}</div>
      <div><b>الحالة</b>${esc(statusAr(o.status))}</div>
    </div>
    <table>
      <thead><tr><th>المرحلة</th><th>بتبدأ بعد</th><th class="th-num">سعر القطعة</th><th class="th-num">مقبول</th><th class="th-num">مرفوض</th></tr></thead>
      <tbody>${stages.map((s) => `<tr>
        <td>${esc(s.name_ar)}</td>
        <td>${esc(depListIn(s.depends_on, stages))}</td>
        <td class="num">${money(s.piece_price)}</td>
        <td class="num">${num(s.accepted_qty)}</td>
        <td class="num">${num(s.rejected_qty)}</td></tr>`).join('')}</tbody>
    </table>
    <h1 class="doc-title" style="margin-top:18px;font-size:14px">الشنط</h1>
    <table>
      <thead><tr><th>الكود</th><th>المقاس</th><th>اللون</th><th class="th-num">العدد</th><th>المرحلة</th></tr></thead>
      <tbody>${bundles.map((b) => `<tr>
        <td>${esc(b.code)}</td><td>${esc(b.size)}</td><td>${esc(colourAr(b.colour_label))}</td>
        <td class="num">${num(b.quantity)}</td>
        <td>${esc(b.current_stage_name || (b.current_stage ? stageName(b.current_stage) : '—'))}</td></tr>`).join('')}</tbody>
    </table>
    <div class="sign"><div>توقيع رئيس العمال</div><div>توقيع الإدارة</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(new Date().toISOString())}</div>`);
}

/* Single label = the bundle's own code, printed as many times as asked. */
async function printLabels(order, bundle) {
  if (!bundle) return;
  const r = await copiesDialog(`ليبل ${bundle.code}`, bundle).catch(() => null);
  if (!r) return;
  printLabelSheet(order, [bundle], Number(r.copies || 1));
}

/* Print every live bundle: one code each, one label per bundle by default. */
function printAllLabels(order, bundles) {
  const live = (bundles || []).filter((b) => b.status !== 'cancelled');
  if (!live.length) return;
  printLabelSheet(order, live, 1);
}

/* ------------------------------------------------------------------ الليبلات
   ليبل واحد للشنطة، والكود اللي عليه هو كود الشنطة نفسه. الطبع بيتكرر بنفس
   الكود عدد المرات اللي تتطلبها — يعني الشنطة الواحدة ممكن تاخد ليبل على
   الضهر وليبل على الجنب، والاتنين بنفس الرقم. مفيش كود لكل قطعة: الكود
   بيعرّف الشنطة، والعدد بيتكتب عليها.
   مفيش حد أقصى للنسخ، بس فيه سقف للورق في الصفحة الواحدة عشان الطباعة
   ما تتعلقش لو حد كتب 500 نسخة بالغلط. */
function copiesDialog(title, bundle) {
  return formDialog(title, [
    { key: 'copies', label: 'عدد الليبلات', type: 'number', min: 1, value: 1, required: true,
      hint: `كلهم بنفس الكود ${bundle.code} — الكود بيعرّف الشنطة، والعدد مكتوب عليها` },
  ]);
}

/* مقاسات الليبل بتيجي من label_settings وقت الطبع، فاللي بيظبط الورق في
   الإعدادات بيشوف نفس النتيجة على الطابعة. القراءة بتفشل بهدوء وترجع
   الافتراضي لو الجدول لسه مش موجود أو المستخدم مالوش قراءة. */
let LABEL_DEFAULTS_CACHE = null;
async function labelSettings() {
  if (LABEL_DEFAULTS_CACHE) return LABEL_DEFAULTS_CACHE;
  const fallback = {
    label_w_mm: 50, label_h_mm: 30, per_row: 3, barcode_height: 38,
    show_customer: true, show_model: true, show_colour: true,
    show_quantity: true, show_order: true,
  };
  const rows = await OB.view('label_settings').catch(() => []);
  LABEL_DEFAULTS_CACHE = Object.assign(fallback, (rows && rows[0]) || {});
  return LABEL_DEFAULTS_CACHE;
}

async function openLabelSettingsDialog() {
  const cfg=await labelSettings(), keys=['model','customer','colour','quantity','order'], labels=['الموديل','العميل','اللون','العدد','أمر التشغيل'];
  const v=await formDialog('إعدادات ليبل الشنط',[
    ...[['width','العرض (مم)',cfg.label_w_mm,20],['height','الارتفاع (مم)',cfg.label_h_mm,10],['perRow','عدد الليبلات في الصف',cfg.per_row,1],['barcodeHeight','ارتفاع الباركود',cfg.barcode_height,20]].map(([key,label,value,min])=>({key,label,type:'number',value:String(value),min,step:1,half:true})),
    {key:'show',label:'البيانات اللي تظهر على الليبل',type:'chips',value:keys.filter(k=>cfg['show_'+k]!==false),options:keys.map((value,i)=>({value,label:labels[i]}))},
  ]);
  if(!v)return;
  const w=+v.width,h=+v.height,r=+v.perRow,b=+v.barcodeHeight;
  if(w<20||w>210||h<10||h>297||r<1||r>6||b<20||b>120){notifyErr('راجع المقاسات وعدد الليبلات — القيم خارج الحدود المسموحة');return;}
  try{await rpc('rpc_save_label_settings',{p_patch:{label_w_mm:w,label_h_mm:h,per_row:r,barcode_height:b,...Object.fromEntries(keys.map(k=>['show_'+k,v.show.includes(k)]))}});LABEL_DEFAULTS_CACHE=null;await labelSettings();notify('اتحفظت إعدادات الليبل');}
  catch(err){notifyErr(humanError(err));}
}

/* The label body is shared by the single-bundle preview and the sheet, so the
   preview cannot drift from what actually prints. */
function labelCell(order, bundle, code, cfg) {
  const s = cfg || {};
  const top = [s.show_model !== false ? esc(order.model_name) : null,
    s.show_customer !== false ? esc(order.customer_name) : null].filter(Boolean).join(' · ');
  const mid = s.show_colour !== false ? `مقاس ${esc(bundle.size)} · ${esc(colourAr(bundle.colour_label))}`
    : `مقاس ${esc(bundle.size)}`;
  return `
    <div class="lbl-cell" style="width:${Number(s.label_w_mm || 50)}mm;min-height:${Number(s.label_h_mm || 30)}mm">
      ${top ? `<div class="lbl-top">${top}</div>` : ''}
      <div class="lbl-mid">${mid}</div>
      <div class="lbl-bar">${barcodeSVG(code, { height: Number(s.barcode_height || 38), unit: 1.5, quiet: 6 })}</div>
      <div class="lbl-code mono">${esc(code)}</div>
      ${s.show_quantity !== false ? `<div class="lbl-qty">${num(bundle.quantity)} قطعة</div>` : ''}
      ${s.show_order !== false ? `<div class="lbl-ord">${esc(order.code)}</div>` : ''}
    </div>`;
}

async function printLabelSheet(order, bundles, copies) {
  const cfg = await labelSettings();
  const per = Math.max(1, Number(copies || 1));
  const cells = [];
  bundles.forEach((bundle) => {
    for (let i = 0; i < per; i += 1) cells.push(labelCell(order, bundle, bundle.code, cfg));
  });

  const title = bundles.length === 1 ? `ليبلات ${bundles[0].code}` : 'ليبلات كل الشنط';
  printDocInline(title, `
    ${docHeader('ليبلات شنط', bundles.length === 1 ? bundles[0].code : order.code)}
    <p class="hint">${num(cells.length)} ليبل · ${num(bundles.length)} شنطة · ${num(bundles.reduce((s, b) => s + Number(b.quantity), 0))} قطعة</p>
    <div class="labels">${cells.join('')}</div>
    <style>
      .labels{display:grid;grid-template-columns:repeat(${Number(cfg.per_row || 3)},1fr);gap:5mm;margin-top:6mm}
      .lbl-cell{border:1px dashed var(--dash);border-radius:4px;padding:3mm;text-align:center;
        page-break-inside:avoid;break-inside:avoid}
      .lbl-top{font-size:8px;color:var(--ink-soft)}
      .lbl-mid{font-size:10px;font-weight:700;margin:1mm 0}
      .lbl-bar svg{max-width:100%}
      .lbl-code{font-size:12px;font-weight:700;letter-spacing:.1em}
      .lbl-qty{font-size:9px;color:var(--ink-soft)}
      .lbl-ord{font-size:7px;color:var(--ink-faint)}
      @media print{ .labels{grid-template-columns:repeat(${Number(cfg.per_row || 3)},1fr)} }
    </style>`);
}

function printDeliveryDoc(order, delivery, lines) {
  const total = lines.reduce((s, l) => s + Number(l.quantity), 0);
  printDoc(`إذن تسليم ${delivery.code}`, `
    ${docHeader('إذن تسليم', delivery.code)}
    <div class="party">
      <div><b>العميل</b>${esc(order.customer_name)}</div>
      <div><b>الأمر</b>${esc(order.code)} · ${esc(order.model_name)}</div>
      <div><b>التاريخ</b>${dateAr(delivery.delivered_on || delivery.delivery_date)}</div>
      <div><b>إجمالي القطع</b>${num(total)}</div>
    </div>
    <table>
      <thead><tr><th>اللون</th><th>المقاس</th><th class="th-num">الكمية</th></tr></thead>
      <tbody>${lines.map((l) => `<tr><td>${esc(l.colour || l.color || '')}</td><td>${esc(l.size)}</td>
        <td class="num">${num(l.quantity)}</td></tr>`).join('')}</tbody>
      <tfoot><tr><td colspan="2">الإجمالي</td><td class="num">${num(total)}</td></tr></tfoot>
    </table>
    ${delivery.notes ? `<p class="hint">ملاحظات: ${esc(delivery.notes)}</p>` : ''}
    <div class="bar-area">${barcodeSVG(delivery.code, { height: 48, unit: 1.8 })}</div>
    <div class="sign"><div>توقيع المستلم</div><div>توقيع المصنع</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================