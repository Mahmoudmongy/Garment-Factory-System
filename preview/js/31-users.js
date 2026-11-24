   المستخدمون والصلاحيات
   ========================================================================== */
async function pageUsers() {
  loading();
  if (!can('system.user.manage')) {
    app.innerHTML = `<h1>المستخدمون والصلاحيات</h1>
      <div class="err">مالكش صلاحية إدارة المستخدمين.</div>`;
    return;
  }
  const users = await view('users');
  const roles = META.roles || [];
  const roleName = Object.fromEntries(roles.map((r) => [r.key, r.name_ar]));

  app.innerHTML = `
    ${pageHead('المستخدمين والصلاحيات',
      'كل واحد بيدخل باسم مستخدم وكلمة سر، والصلاحيات بتتحدد من الدور وتتظبط لشخص معيّن لو احتجت',
      `<button class="btn btn-primary" id="newUser">${btnIcon('plus', 'مستخدم جديد')}</button>`)}

    <section class="card">
      <div class="card-head"><h2>المستخدمين</h2></div>
      ${tbl([
        { label: 'اسم المستخدم', render: (r) => `<b class="mono">${esc(r.username)}</b>` },
        { label: 'الاسم', render: (r) => esc(r.display_name || '—') },
        { label: 'الموظف', render: (r) => (r.employee_name
          ? `${esc(r.employee_name)} <span class="hint mono">${esc(r.employee_code || '')}</span>` : '—') },
        { label: 'الأدوار', render: (r) => ((r.roles || []).length
          ? (r.roles || []).map((k) => `<span class="chip">${esc(roleName[k] || k)}</span>`).join(' ')
          : '<span class="hint">—</span>') },
        { label: 'الحالة', render: (r) => r.is_active
            ? '<span style="color:var(--good)">شغّال</span>'
            : '<span style="color:var(--bad)">موقوف</span>' },
        { label: '', render: (r) =>
          `<button class="btn btn-sm btn-ghost" data-manage="${esc(r.id)}">إدارة</button>` },
      ], users, 'مفيش مستخدمين')}
    </section>`;

  app.querySelectorAll('[data-manage]').forEach((b) => {
    b.onclick = () => manageUser(users.find((u) => u.id === b.dataset.manage), roles);
  });
  $('#newUser').onclick = () => newUser(roles);
}

/* بانل واحد لكل حاجة: الاسم والأدوار وكلمة السر والحالة والصلاحيات،
   زي شاشة المرجع بالظبط — بدل ما المستخدم يتنقل بين ثلاث حوارات. */
async function manageUser(u, roles) {
  if (!u) return;
  const isSelf = u.id === PROFILE?.id;

  const fromRole = new Set();
  (u.roles || []).forEach((k) => {
    const r = roles.find((x) => x.key === k);
    (r?.perms || []).forEach((p) => fromRole.add(p));
  });
  const overrides = u.overrides || {};
  const groups = {};
  (META.permissions || []).forEach((p) => {
    (groups[p.group_ar] = groups[p.group_ar] || []).push(p);
  });

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal" style="max-width:760px">
    <h3>إدارة ${esc(u.display_name || u.username)}</h3>

    <div class="field">
      <label class="label" for="muReason">السبب (مطلوب لأي تغيير)</label>
      <input class="input" id="muReason" placeholder="مثال: نقل الموظف لقسم الجودة">
    </div>

    <div class="field">
      <label class="label" for="muDisplay">الاسم الظاهر</label>
      <input class="input" id="muDisplay" value="${esc(u.display_name || '')}">
    </div>

    <div class="field">
      <label class="label">الأدوار</label>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        ${roles.map((r) => `<button type="button" class="btn btn-sm
          ${(u.roles || []).includes(r.key) ? 'btn-primary' : 'btn-ghost'}"
          data-role="${esc(r.key)}">${(u.roles || []).includes(r.key) ? '✓ ' : '+ '}${esc(r.name_ar)}</button>`).join('')}
      </div>
      <div class="hint">الدور بيحدد الصلاحيات الافتراضية، والاستثناءات تحت بتزيد أو تمنع.</div>
    </div>

    <div class="field">
      <label class="label" for="muPass">كلمة سر جديدة</label>
      <input class="input" id="muPass" type="password" autocomplete="new-password"
        placeholder="سيبها فاضية لو مش عايز تغيّرها">
    </div>

    <h2 style="font-size:13px;margin:16px 0 6px">صلاحيات خاصة (فوق الدور)</h2>
    <div class="hint" style="margin-bottom:8px">
      العلامة الفاتحة = جاية من الدور. اضغط علشان تدي صلاحية زيادة أو تمنع صلاحية جاية من الدور.
    </div>
    <div style="max-height:42vh;overflow:auto;padding-inline-end:4px">
      ${Object.entries(groups).map(([g, perms]) => `
        <div style="margin-bottom:12px">
          <div class="hint" style="margin:0 0 4px">${esc(g)}</div>
          <div style="display:flex;gap:6px;flex-wrap:wrap">
            ${perms.map((p) => {
              const inherited = fromRole.has(p.code);
              const on = p.code in overrides ? overrides[p.code] : inherited;
              const extra = on && !inherited;
              return `<button type="button" class="btn btn-sm ${extra ? 'btn-primary' : 'btn-ghost'}"
                data-perm="${esc(p.code)}" data-on="${on ? '1' : '0'}"
                data-inherited="${inherited ? '1' : '0'}"
                title="${inherited ? 'جاية من الدور' : ''}"
                style="${on ? '' : 'opacity:.55'}">${on ? '✓ ' : ''}${esc(p.name_ar)}${inherited ? ' ·' : ''}</button>`;
            }).join('')}
          </div>
        </div>`).join('')}
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      <button type="button" class="btn btn-danger" data-toggle-active style="margin-inline-start:auto">
        ${u.is_active ? 'إيقاف المستخدم' : 'تنشيط المستخدم'}</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const form = mask.querySelector('form');
  const picked = new Set(u.roles || []);

  form.querySelectorAll('[data-role]').forEach((b) => {
    b.onclick = () => {
      const k = b.dataset.role;
      if (picked.has(k)) { picked.delete(k); b.classList.remove('btn-primary'); b.classList.add('btn-ghost'); b.textContent = '+ ' + b.textContent.slice(2); }
      else { picked.add(k); b.classList.add('btn-primary'); b.classList.remove('btn-ghost'); b.textContent = '✓ ' + b.textContent.slice(2); }
    };
  });

  /* الصلاحيات بتتحسب مقابل الدور المختار حاليًا، مش الدور المحفوظ،
     عشان لو غيّرت الدور البانل يتصرف على الأساس الجديد. */
  const rolePerms = () => {
    const s = new Set();
    picked.forEach((k) => (roles.find((x) => x.key === k)?.perms || []).forEach((p) => s.add(p)));
    return s;
  };
  form.querySelectorAll('[data-perm]').forEach((b) => {
    b.onclick = () => {
      const nowOn = b.dataset.on !== '1';
      b.dataset.on = nowOn ? '1' : '0';
      const inherited = rolePerms().has(b.dataset.perm);
      b.dataset.inherited = inherited ? '1' : '0';
      b.style.opacity = nowOn ? '' : '.55';
      b.classList.toggle('btn-primary', nowOn && !inherited);
      b.classList.toggle('btn-ghost', !(nowOn && !inherited));
      const label = b.textContent.replace(/^[✓+]\s*/, '').replace(/\s*·$/, '');
      b.textContent = (nowOn ? '✓ ' : '') + label + (inherited ? ' ·' : '');
    };
  });

  form.querySelector('[data-toggle-active]').onclick = async () => {
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { notifyErr(ERRORS.E_REASON_REQUIRED); return; }
    try {
      await rpc('rpc_set_profile_active', {
        p_profile: u.id, p_active: !u.is_active, p_reason: reason,
      });
      notify(u.is_active ? 'المستخدم اتوقف' : 'المستخدم اتنشط');
      mask.remove();
      pageUsers();
    } catch (e) { notifyErr(humanError(e)); }
  };

  form.onsubmit = async (e) => {
    e.preventDefault();
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { notifyErr(ERRORS.E_REASON_REQUIRED); return; }
    const display = form.querySelector('#muDisplay').value.trim();
    const pass = form.querySelector('#muPass').value;
    if (!picked.size) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
    if (pass && pass.length < 8) { notify('كلمة السر لازم ٨ حروف على الأقل'); return; }

    const diff = {};
    form.querySelectorAll('[data-perm]').forEach((b) => {
      const code = b.dataset.perm;
      const inherited = rolePerms().has(code);
      const on = b.dataset.on === '1';
      if (on !== inherited) diff[code] = on;
    });

    /* v2 grants and revokes one role and one permission at a time, so the desired
       end state is diffed against what is saved and only the difference is sent.
       Each call is separate: if one fails the earlier ones are already committed,
       so the message has to name the step that stopped. */
    const before = new Set(u.roles || []);
    const overrides = u.overrides || {};
    const rolesToAdd = [...picked].filter((k) => !before.has(k));
    const rolesToDrop = [...before].filter((k) => !picked.has(k));
    const permsToSet = Object.entries(diff)
      .filter(([code, on]) => (overrides[code] === true) !== on)
      .map(([code, on]) => [code, on ? 'grant' : 'deny']);

    let step = 'الاسم';
    try {
      /* rpc_update_profile only edits the signed-in user; another user's display
         name is not writable, so skip it rather than fail the whole save. */
      const me = (META.profile || {}).id;
      if (display && me && u.id === me) {
        await rpc('rpc_update_profile', { p_patch: { display_name: display } });
      }
      step = 'الأدوار';
      for (const code of rolesToDrop) {
        await rpc('rpc_revoke_role', { p_profile: u.id, p_role_code: code, p_reason: reason });
      }
      for (const code of rolesToAdd) {
        await rpc('rpc_assign_role', { p_profile: u.id, p_role_code: code, p_reason: reason });
      }
      step = 'الصلاحيات';
      for (const [code, effect] of permsToSet) {
        await rpc('rpc_set_user_permission', {
          p_profile: u.id, p_key: code, p_effect: effect, p_reason: reason,
        });
      }
      if (pass) {
        step = 'كلمة السر';
        await OB.adminSetPassword({ id: u.id, password: pass });
      }
      mask.remove();
      notify('اتحفظ');
      pageUsers();
    } catch (err) {
      notifyErr(`${step}: ${humanError(err)}`);
    }
  };

  form.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => mask.remove(); });
  mask.onclick = (e) => { if (e.target === mask) mask.remove(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') mask.remove(); };
}

// Roles are the template: ticking one fills the permission grid with what that job
// normally gets, and the operator adjusts from there.
async function newUser(roles) {
  const perms = META.permissions || [];
  const groups = {};
  perms.forEach((p) => {
    const g = String(p.code || p).split('.')[0];
    groups[g] = groups[g] || [];
    groups[g].push(p);
  });
  const groupAr = { account: 'الحسابات', customer: 'العملاء', employee: 'الموظفين',
    expense: 'المصروفات', inventory: 'المخزن', machine: 'الماكينات',
    production: 'الإنتاج', reports: 'التقارير', system: 'النظام', audit: 'السجل' };

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <div class="modal-head">
      <h3>مستخدم جديد</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>
    <div class="field">
      <label class="label" for="nuUser">اسم المستخدم (إنجليزي)</label>
      <input class="input" id="nuUser" dir="ltr" autocomplete="off">
      <div class="hint">حروف صغيرة وأرقام، من 3 لـ30 حرف</div>
    </div>
    <div class="field">
      <label class="label" for="nuName">الاسم اللي يظهر</label>
      <input class="input" id="nuName">
    </div>
    <div class="field">
      <label class="label" for="nuPass">كلمة السر</label>
      <input class="input" id="nuPass" type="password" autocomplete="new-password">
      <div class="hint">10 حروف على الأقل</div>
    </div>
    <div class="field">
      <span class="label">الأدوار</span>
      <div class="chip-pick">
        ${roles.map((r) => `<label class="chip chip-pick-item">
          <input type="checkbox" class="sr-only" value="${esc(r.key)}">
          <span>${esc(r.name_ar)}</span></label>`).join('')}
      </div>
    </div>
    <div class="field">
      <span class="label">صلاحيات إضافية (فوق الدور)</span>
      <div class="perm-box">
        ${Object.entries(groups).map(([g, list]) => `<div class="perm-group">
          <div class="perm-group-head">${esc(groupAr[g] || g)}</div>
          ${list.map((pm) => `<label class="perm-row">
            <input type="checkbox" value="${esc(pm.code || pm)}">
            <span>${esc(pm.name_ar || pm.code || pm)}</span></label>`).join('')}
        </div>`).join('')}
      </div>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.querySelector('#nuUser').focus();

  const closed = await new Promise((resolve) => {
    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const pickedRoles = [...form.querySelectorAll('.chip-pick input:checked')]
        .map((i) => i.value);
      if (!pickedRoles.length) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
      close({
        username: form.querySelector('#nuUser').value.trim(),
        display: form.querySelector('#nuName').value.trim(),
        password: form.querySelector('#nuPass').value,
        roles: pickedRoles,
      });
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
  });
  if (!closed) return;
  if (!closed.username) { notify('اكتب اسم المستخدم'); return; }
  if (!closed.password || closed.password.length < 10) {
    notify('كلمة السر لازم 10 حروف على الأقل'); return;
  }

  try {
    /* تسجيل الدخول نفسه مستخدم auth، وده بس اللي الـ edge function يقدر
       يعمله بالمفتاح الخاص. بعدها بينادي rpc_create_profile بتوكننا،
       فحص الصلاحيات بيفضل شغال في قاعدة البيانات. */
    await OB.adminCreateUser({
      username: closed.username, password: closed.password,
      display_name: closed.display || closed.username, roles: closed.roles,
    });
    pageUsers();
  } catch (e) { notifyErr(humanError(e)); }
}

// A checkbox per role; the caller gets the chosen keys or null when cancelled.
function pickRoles(roles, current) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <h3>الدور الوظيفي</h3>
      <p class="hint" style="margin-top:0">الدور هو القالب اللي بيحدد الصلاحيات الافتراضية.</p>
      ${roles.map((r) => `<label style="display:flex;gap:8px;align-items:center;padding:7px 0">
        <input type="checkbox" value="${esc(r.key)}"
          ${current.includes(r.key) ? 'checked' : ''}>
        <span>${esc(r.name_ar)}</span>
        <code class="mono hint" style="margin-inline-start:auto">${num((r.perms || []).length)} صلاحية</code>
      </label>`).join('')}
      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    mask.tabIndex = -1;
    mask.focus();
    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const picked = [...form.querySelectorAll('input:checked')].map((i) => i.value);
      if (!picked.length) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
      close(picked);
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
  });
}

// The permission matrix. A box starts ticked when the role grants it; unticking it
// writes an explicit deny, so the row differs from the template in either direction.
/* ============================================================================
