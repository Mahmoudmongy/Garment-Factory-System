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
  const roles = (META.roles || []).filter((r) => r.key !== 'super_admin');
  const roleName = Object.fromEntries(roles.map((r) => [r.key, r.name_ar]));
  roleName.super_admin = 'Super Admin';
  /* الحسابات اللي مربوطة بموظف بتتعلّم، والباقي بيتاخد من قايمة الموظفين
     اللي لسه بلا حساب — البديهي إن الأدمن يختار من قايمة جاهزة مش يكتب اسم. */
  const employees = await view('workers').catch(() => []);
  const takenEmployeeIds = new Set(users.map((u) => u.employee_id).filter(Boolean));
  const employeePickOptions = (currentId) => [
    { value: '', label: '— بدون موظف —' },
    ...employees
      .filter((e) => !takenEmployeeIds.has(e.id) || e.id === currentId)
      .map((e) => ({ value: e.id, label: `${e.code || ''} · ${e.full_name || ''}` })),
  ];

  const userActions = `<button class="btn btn-primary" id="newUser">${btnIcon('plus', 'مستخدم جديد')}</button>`
    + (PROFILE?.is_superuser ? '<button class="btn btn-danger" id="deleteHiddenUser">حذف حساب غير ظاهر</button>' : '');

  app.innerHTML = `
    ${pageHead('المستخدمين والصلاحيات',
      'كل واحد بيدخل باسم مستخدم وكلمة سر، والصلاحيات بتتحدد من الدور وتتظبط لشخص معيّن لو احتجت',
      userActions)}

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
        { label: 'اتعمل في', render: (r) => `<span class="hint">${esc(dateAr(r.created_at))}</span>` },
        { label: '', render: (r) => (r.roles || []).includes('super_admin')
          ? '<span class="chip">حساب Super Admin محمي</span>'
          : `<button class="btn btn-sm btn-ghost" data-manage="${esc(r.id)}">إدارة</button>` },
      ], users, 'مفيش مستخدمين')}
    </section>

`;
  app.querySelectorAll('[data-manage]').forEach((b) => {
    b.onclick = () => manageUser(users.find((u) => u.id === b.dataset.manage), roles,
      employeePickOptions);
  });
  $('#newUser').onclick = () => newUser(roles, { employeeOptions: employeePickOptions });
  const deleteHiddenButton = $('#deleteHiddenUser');
  if (deleteHiddenButton) deleteHiddenButton.onclick = deleteHiddenUser;
}

/* Super Admin can delete an account hidden by the privacy policy without
   exposing its profile in the directory. The server resolves the username. */
async function deleteHiddenUser() {
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal" style="max-width:440px">
    <h3>حذف حساب غير ظاهر</h3>
    <p class="hint">اكتب اسم المستخدم للحساب المطلوب حذفه. الحسابات ذات صلاحية Super Admin لا تظهر في القائمة.</p>
    <div class="field">
      <label class="label" for="duUser">اسم المستخدم</label>
      <input class="input" id="duUser" dir="ltr" autocomplete="off" required>
    </div>
    <div class="field">
      <label class="label" for="duReason">سبب الحذف</label>
      <input class="input" id="duReason" required>
    </div>
    <div class="form-err" id="duErr" role="alert"></div>
    <div class="acts">
      <button type="submit" class="btn btn-danger">حذف نهائي</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  const form = mask.querySelector('form');
  const fail = (message) => { form.querySelector('#duErr').textContent = message; };
  form.onsubmit = async (event) => {
    event.preventDefault();
    const username = form.querySelector('#duUser').value.trim();
    const reason = form.querySelector('#duReason').value.trim();
    if (!username || !reason) { fail(ERRORS.E_REASON_REQUIRED); return; }
    if (!window.confirm('تأكيد الحذف النهائي للحساب ' + username + '؟')) return;
    const submit = form.querySelector('[type="submit"]');
    submit.disabled = true;
    try {
      await OB.adminDeleteUser({ username, reason });
      mask.remove();
      notify('تم حذف المستخدم');
      pageUsers();
    } catch (error) {
      submit.disabled = false;
      fail(humanError(error));
    }
  };
  form.querySelector('[data-cancel]').onclick = () => mask.remove();
  mask.onclick = (event) => { if (event.target === mask) mask.remove(); };
}

/* بانل واحد لكل حاجة: الاسم والأدوار وكلمة السر والحالة والصلاحيات،
   زي شاشة المرجع بالظبط — بدل ما المستخدم يتنقل بين ثلاث حوارات. */
async function manageUser(u, roles, employeePickOptions) {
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

    ${employeePickOptions ? `<div class="field">
      <label class="label" for="muEmployee">الموظف المرتبط</label>
      <select class="input" id="muEmployee">
        ${employeePickOptions(u.employee_id).map((o) => `<option value="${esc(o.value)}"
          ${o.value === (u.employee_id || '') ? 'selected' : ''}>${esc(o.label)}</option>`).join('')}
      </select>
      <div class="hint">الحساب مربط ببطاقة الموظف عشان شغله وأجره يتحسبوا لنفس الشخص. الموظف اللي عنده حساب مش بيظهر هنا.</div>
    </div>` : ''}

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
      <div class="pw-meter" id="muPassMeter" aria-live="polite"></div>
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

    <div class="form-err" id="muErr" role="alert"></div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      ${!isSelf ? '<button type="button" class="btn btn-danger" data-delete-user>حذف المستخدم</button>' : ''}
      <button type="button" class="btn btn-danger" data-toggle-active style="margin-inline-start:auto">
        ${u.is_active ? 'إيقاف المستخدم' : 'تنشيط المستخدم'}</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const form = mask.querySelector('form');
  const picked = new Set(u.roles || []);
  bindPassword(form.querySelector('#muPass'), form.querySelector('#muPassMeter'));
  const fail = (msg) => {
    const box = form.querySelector('#muErr');
    box.textContent = msg;
    box.scrollIntoView({ block: 'nearest' });
  };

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

  const deleteButton = form.querySelector('[data-delete-user]');
  if (deleteButton) deleteButton.onclick = async () => {
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { fail(ERRORS.E_REASON_REQUIRED); return; }
    const label = u.display_name || u.username;
    if (!window.confirm('تأكيد الحذف النهائي لحساب ' + label + ' (' + u.username + ')؟ سجل الحركات المالية والإنتاجية سيظل محفوظاً، لكن الحساب لن يستطيع تسجيل الدخول.')) return;
    deleteButton.disabled = true;
    try {
      await OB.adminDeleteUser({ id: u.id, reason });
      mask.remove();
      notify('تم حذف المستخدم');
      pageUsers();
    } catch (e) {
      deleteButton.disabled = false;
      notifyErr(humanError(e));
    }
  };
  form.querySelector('[data-toggle-active]').onclick = async () => {
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { fail(ERRORS.E_REASON_REQUIRED); return; }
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
    if (!reason) { fail(ERRORS.E_REASON_REQUIRED); return; }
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
      step = 'الموظف';
      const empPick = form.querySelector('#muEmployee');
      const empNext = empPick ? (empPick.value || null) : (u.employee_id || null);
      if (empNext !== (u.employee_id || null)) {
        await rpc('rpc_set_profile_employee', {
          p_profile: u.id, p_employee: empNext, p_reason: reason,
        });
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
//
// opts.employee   {id, full_name} — the account is attached to this employee and
//                 the caller is told when it is made, instead of saving it here.
// opts.onCreated  called with the created account; the modal closes first.
async function newUser(roles, opts) {
  const options = opts || {};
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
  mask.innerHTML = `<form class="modal" novalidate>
    <div class="modal-head">
      <h3>مستخدم جديد</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>
    ${options.employee ? `<div class="hint" style="margin:-4px 0 12px">
      الحساب هيتعلّق بـ ${esc(options.employee.full_name || 'الموظف ده')} — بيتعمل لما تحفظ الموظف.
    </div>` : ''}
    <div class="field">
      <label class="label" for="nuUser">اسم المستخدم (حروف إنجليزية فقط)</label>
      <input class="input" id="nuUser" dir="ltr" autocomplete="off" spellcheck="false">
      <div class="hint">حروف إنجليزية فقط، من 3 لـ30 حرف — من غير أرقام أو رموز</div>
    </div>
    <div class="field">
      <label class="label" for="nuName">الاسم اللي يظهر</label>
      <input class="input" id="nuName">
    </div>
    <div class="field">
      <label class="label" for="nuPass">كلمة السر</label>
      <input class="input" id="nuPass" type="password" autocomplete="new-password">
      <div class="pw-meter" id="nuPassMeter" aria-live="polite"></div>
    </div>
    ${options.employeeOptions && !options.employee ? `<div class="field">
      <label class="label" for="nuEmployee">الموظف المرتبط</label>
      <select class="input" id="nuEmployee">
        ${options.employeeOptions(null).map((o) => `<option value="${esc(o.value)}">${esc(o.label)}</option>`).join('')}
      </select>
      <div class="hint">لو الحساب لموظف موجود، اختاره هنا — وإلا سيبه فاضي وتربطه بعدين من الإدارة.</div>
    </div>` : ''}
    <div class="field">
      <span class="label">الأدوار</span>
      <div class="chip-pick">
        ${roles.map((r) => `<label class="chip chip-pick-item" data-role-wrap="${esc(r.key)}">
          <input type="checkbox" class="sr-only" value="${esc(r.key)}">
          <span>${esc(r.name_ar)}</span></label>`).join('')}
      </div>
      <div class="hint">اختيار الدور بيعمل علامة على صلاحياته الافتراضية تحت، وتقدر تعدّل بعدها.</div>
    </div>
    <div class="field">
      <span class="label">صلاحيات إضافية (فوق الدور)</span>
      <div class="perm-box">
        ${Object.entries(groups).map(([g, list]) => `<div class="perm-group">
          <div class="perm-group-head">${esc(groupAr[g] || g)}</div>
          ${list.map((pm) => `<label class="perm-row">
            <input type="checkbox" value="${esc(pm.code || pm)}" data-perm>
            <span>${esc(pm.name_ar || pm.code || pm)}</span></label>`).join('')}
        </div>`).join('')}
      </div>
    </div>
    <div class="form-err" id="nuErr" role="alert"></div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);

  const form = mask.querySelector('form');
  const errBox = mask.querySelector('#nuErr');
  const passInput = mask.querySelector('#nuPass');
  const employeeField = mask.querySelector('#nuEmployee');
  const close = (val) => { mask.remove(); resolveClosed(val); };
  let resolveClosed = () => {};

  bindPassword(passInput, mask.querySelector('#nuPassMeter'));

  /* Ticking a role ticks the permissions that role grants. Unticking removes
     only what that role brought — a box the operator ticked by hand stays, so
     adding a second role never wipes manual work. */
  const boxes = [...form.querySelectorAll('[data-perm]')];
  const permsOf = (key) => new Set((roles.find((r) => r.key === key) || {}).perms || []);
  form.querySelectorAll('.chip-pick input').forEach((cb) => {
    /* The chip highlight is driven here instead of CSS :has(), which older
       WebViews shipped by phone vendors still do not support — the chip would
       look unselected while the box under it was ticked. */
    const wrap = cb.closest('.chip-pick-item');
    if (wrap) wrap.classList.toggle('is-on', cb.checked);
    cb.onchange = () => {
      if (wrap) wrap.classList.toggle('is-on', cb.checked);
      const list = permsOf(cb.value);
      boxes.forEach((b) => {
        if (!list.has(b.value)) return;
        b.checked = cb.checked;
      });
    };
  });

  const fail = (msg) => {
    errBox.textContent = msg;
    errBox.scrollIntoView({ block: 'nearest' });
  };

  const closed = await new Promise((resolve) => {
    resolveClosed = resolve;
    form.onsubmit = (e) => {
      e.preventDefault();
      errBox.textContent = '';

      const username = form.querySelector('#nuUser').value.trim().toLowerCase();
      const display = form.querySelector('#nuName').value.trim();
      const password = passInput.value;
      const pickedRoles = [...form.querySelectorAll('.chip-pick input:checked')]
        .map((i) => i.value);

      /* Validated here, while the modal is open. The previous version closed the
         modal first and validated the returned object afterwards, so every
         error threw the operator out of a form they had just filled in. */
      if (!/^[a-z]{3,30}$/.test(username)) {
        fail(ERRORS.E_USERNAME_INVALID);
        return;
      }
      if (password.length < 10) {
        fail('كلمة السر لازم ١٠ حروف على الأقل');
        return;
      }
      if (!pickedRoles.length) {
        fail(ERRORS.E_ROLE_REQUIRED);
        return;
      }

      close({
        username, display: display || username, password, roles: pickedRoles,
        employee_id: employeeField ? (employeeField.value || null)
          : (options.employee ? options.employee.id : null),
      });
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
  });
  if (!closed) return;

  /* The employee screen validates its own form after this one closes, so it asks
     for the details only and creates the account once the employee row exists —
     the profile has to point at a real employee id. */
  if (options.onPick) { options.onPick(closed); return; }

  /* From here the modal is gone, so a server error has to be reported somewhere
     that survives it. */
  try {
    /* تسجيل الدخول نفسه مستخدم auth، وده بس اللي الـ edge function يقدر
       يعمله بالمفتاح الخاص. بعدها بينادي rpc_create_profile بتوكننا،
       فحص الصلاحيات بيفضل شغال في قاعدة البيانات. */
    await createUserAccount(closed);
    if (options.onCreated) options.onCreated(closed);
    else { notify('اتعمل حساب ' + closed.username); pageUsers(); }
  } catch (e) { notifyErr(humanError(e)); }
}

/* The one place an account is created, so the users screen and the employee
   screen cannot drift apart in what they send. */
async function createUserAccount(details) {
  const made = await OB.adminCreateUser({
    username: details.username, password: details.password,
    display_name: details.display, roles: details.roles,
    employee_id: details.employee_id || null,
  });
  OB.invalidate();
  return made;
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
