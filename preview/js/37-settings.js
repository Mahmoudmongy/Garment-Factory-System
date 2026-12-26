/*
   إعدادات المصنع
   ========================================================================== */
/* الاسم والشعار بقوا بيانات مش كود. الشاشة دي هي المكان الوحيد اللي بيكتبهم،
   وكل مكان تاني (القائمة، الدخول، كشف الحساب، الطباعة) بيقرأ من نفس الصف.
   الصورة بتتصغّر هنا قبل الحفظ: الحد في القاعدة 400KB، والشعار اللي بيتحط في
   رأس مستند مش محتاج أكتر من 512 بكسل. */
const BRAND_LOGO_EDGE = 512;
const BRAND_LOGO_MAX_BYTES = 400000;

/* بيحوّل الصورة لـdata URL بعد تصغيرها. لو المتصفح رفض القراءة (صيغة غريبة
   من موبايل قديم) بنقول للمستخدم بدل ما نحفظ حاجة مكسورة. */
async function brandLogoDataUrl(file) {
  if (!file) return null;
  if (!/^image\/(png|jpeg|webp)$/.test(file.type)) {
    throw new Error('E_IMAGE_TYPE|' + (file.type || '?'));
  }
  let bitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch (e) {
    throw new Error('E_IMAGE_TYPE|' + (file.type || '?'));
  }
  const scale = Math.min(1, BRAND_LOGO_EDGE / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(bitmap.width * scale));
  canvas.height = Math.max(1, Math.round(bitmap.height * scale));
  canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  /* webp بيطلع أصغر بكتير؛ لو المتصفح ما بيدعموش بيرجع png تلقائيًا */
  let data = canvas.toDataURL('image/webp', 0.9);
  if (data.startsWith('data:image/png')) data = canvas.toDataURL('image/png');
  if (data.length > BRAND_LOGO_MAX_BYTES) throw new Error('E_IMAGE_TOO_BIG|logo');
  return data;
}

async function pageSettings() {
  loading();
  const rows = await OB.table('brand_settings', { id: 1 }).catch(() => []);
  const row = (rows && rows[0]) || {};
  let draftLogo = row.logo_data_url || null;
  let cleared = false;

  const paint = () => {
    const name = ($('#setName')?.value || '').trim();
    const shown = name || BRAND_DEFAULTS.doc;
    $('#setPreviewMark').innerHTML = draftLogo
      ? `<img src="${esc(draftLogo)}" alt="شعار المصنع" style="${BRAND_IMG_STYLE}">`
      : esc(shown.trim().charAt(0));
    $('#setPreviewName').textContent = shown;
    $('#setPreviewMeta').textContent = name ? 'تشغيل وإنتاج' : `${BRAND_DEFAULTS.app} · تشغيل وإنتاج`;
    $('#setLogoState').textContent = draftLogo
      ? `الشعار محفوظ — ${Math.round(draftLogo.length / 1024)} كيلوبايت`
      : 'مفيش شعار — بيظهر حرف من الاسم بدله';
    $('#setClearLogo').disabled = !draftLogo;
  };

  app.innerHTML = `
    ${pageHead('إعدادات المصنع', 'الاسم والشعار بيظهروا في القائمة، شاشة الدخول، كشوف الحساب، والطباعة')}
    <div class="grid g2" style="align-items:start">
      <section class="card">
        <div class="card-head"><h2>اسم المصنع</h2></div>
        <div class="field">
          <label class="label" for="setName">الاسم اللي بيطلع في كل حاجة</label>
          <input class="input" id="setName" maxlength="60" placeholder="${esc(BRAND_DEFAULTS.doc)}"
                 value="${esc(row.factory_name || '')}">
          <div class="hint">سيبه فاضي وارجع للاسم الافتراضي (${esc(BRAND_DEFAULTS.doc)})</div>
        </div>
        <div class="field" style="margin-top:14px">
          <label class="label">شعار المصنع</label>
          <div style="display:flex;gap:10px;align-items:center;flex-wrap:wrap">
            <button class="btn btn-ghost" type="button" id="setPickLogo">${btnIcon('upload', 'اختار صورة')}</button>
            <button class="btn btn-ghost" type="button" id="setClearLogo" disabled>شيل الشعار</button>
          </div>
          <div class="hint" id="setLogoState"></div>
          <div class="hint">PNG أو JPG أو WEBP — الصورة بتتصغّر لـ${num(BRAND_LOGO_EDGE)} بكسل قبل الحفظ</div>
          <input id="setLogoFile" type="file" accept="image/png,image/jpeg,image/webp" hidden>
        </div>
        <div class="acts" style="margin-top:16px">
          <button class="btn btn-primary" type="button" id="setSave">حفظ الإعدادات</button>
        </div>
      </section>

      <section class="card">
        <div class="card-head"><h2>معاينة زي ما هتطلع في كشف الحساب</h2></div>
        <div style="display:flex;gap:12px;align-items:center;padding:10px 0">
          <div id="setPreviewMark" style="width:44px;height:44px;border-radius:8px;background:var(--brand);
               color:#fff;display:grid;place-items:center;font-weight:700;font-size:18px;flex:0 0 44px;overflow:hidden"></div>
          <div>
            <div class="sb-title" id="setPreviewName"></div>
            <div class="hint" id="setPreviewMeta"></div>
          </div>
        </div>
        <div class="hint">ده نفس المربع اللي بيطلع فوق كشف الحساب والطباعة وفوق القائمة الجانبية.</div>
      </section>
    </div>`;

  paint();
  $('#setName').oninput = paint;

  $('#setPickLogo').onclick = () => $('#setLogoFile').click();
  $('#setLogoFile').onchange = async (e) => {
    const file = e.target.files && e.target.files[0];
    e.target.value = '';
    if (!file) return;
    try {
      draftLogo = await brandLogoDataUrl(file);
      cleared = false;
      paint();
    } catch (err) {
      notifyErr(err.message.startsWith('E_IMAGE_TOO_BIG')
        ? 'الصورة كبيرة جدًا — جرّب صورة أبسط'
        : 'الملف ده مش صورة PNG أو JPG أو WEBP');
    }
  };
  $('#setClearLogo').onclick = () => { draftLogo = null; cleared = true; paint(); };

  $('#setSave').onclick = async () => {
    const name = ($('#setName').value || '').trim();
    if (name && name.length < 2) { notifyErr('الاسم قصير جدًا'); return; }
    $('#setSave').disabled = true;
    try {
      const saved = await rpc('rpc_save_brand_settings', {
        p_factory_name: name,
        p_logo_data_url: cleared ? null : draftLogo,
        p_clear_logo: cleared,
      });
      await applyBrandSaved(saved);
      notify('اتحفظت إعدادات المصنع');
      await pageSettings();
    } catch (err) {
      $('#setSave').disabled = false;
      /* 404 معناها إن الهجرة 0127 لسه ما اتطبقتش على القاعدة، وهي رسالة
         مختلفة تمامًا عن «الشبكة وقعت» أو «مش معاك صلاحية». */
      notifyErr(err && err.status === 404
        ? 'إعدادات المصنع لسه مش مفعّلة على قاعدة البيانات'
        : humanError(err));
    }
  };
}
