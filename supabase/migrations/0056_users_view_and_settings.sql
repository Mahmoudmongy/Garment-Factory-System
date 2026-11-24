/* ============================================================================
   شاشة المستخدمين بتقرا profiles مباشرة، فكانت بتطلب حقول مش موجودة فيها.

   الكود في preview/js/31-users.js بيقرا r.roles و r.overrides و r.employee_name
   و r.employee_code من view('users'). والـ view دي كانت profiles نفسها، فالأربعة
   دول ماكانوش موجودين: الأدوار بتطلع «—» لكل واحد حتى لو مسجّلة في user_roles،
   والاستثناءات مش بتبان، والموظف المرتبط مش بيتعرض. النتيجة إن الأدمن يحفظ دور
   في البانل ويشوف الشاشة لسه فاضية — اللي هو بالظبط البلاغ.

   الـ view بتجمّع الأدوار والاستثناءات في نفس الصف عشان الشاشة ترسمها من قراية
   واحدة، زي باقي شاشات التطبيق اللي بتقرا view واحدة مش جدول + استعلامين.

   كمان rpc_set_profile_employee: مفيش طريقة للأدمن يربط حساب بموظف بعد الإنشاء.
   rpc_create_profile بياخد p_employee وقت الإنشاء بس، وrpc_update_profile بيعدّل
   الاسم لنفس المستخدم فقط. فالحساب اللي اتعمل قبل ما الموظف يتسجّل بيفضل بلا
   موظف للأبد — وده سبب إن الأكونتات الحالية كلها employee_id = null.

   وأخيرًا جدول label_settings: مقاسات الليبل كانت مكتوبة في CSS الطباعة، فمفيش
   طريقة تغيّرها من الشاشة. الإعدادات بقت صف واحد بيتقري وقت الطبع.
   ========================================================================== */

-- ---------------------------------------------------------------------------
-- fn_raise كود واحد + رسالة اختيارية.
--
-- fn_raise معرّفة بمعاملين، لكن 0040_create_profile.sql بتناديها بمعامل واحد
-- في مسارين (اسم المستخدم فاضي، والموظف عنده حساب). في الحالتين القاعدة بترمي
-- 42883 «function does not exist» بدل الكود المقصود، فالواجهة بتعرض خطأ عام
-- بدل «الموظف عنده حساب». الافتراضي هنا بيخلي النداء بمعامل واحد صحيح، ومش
-- بيغيّر التوقيع فالتوافق مع النداءات القديمة زي ما هو.
-- ---------------------------------------------------------------------------
create or replace function public.fn_raise(p_code text, p_message text default null)
returns void
language plpgsql
immutable
as $$
begin
  raise exception '%', coalesce(p_message, p_code)
    using errcode = 'P0001', detail = p_code;
end;
$$;

-- ---------------------------------------------------------------------------
-- v_ui_users — صف واحد لكل حساب، بأدواره واستثناءاته وموظفه.
-- ---------------------------------------------------------------------------
create or replace view public.v_ui_users as
  select
    p.id,
    p.username,
    p.display_name,
    p.is_active,
    p.employee_id,
    e.full_name                             as employee_name,
    e.code                                  as employee_code,
    p.created_at,

    /* الأدوار كأكواد: الشاشة بتترجمها للعربي من META.roles، عشان الاسم لو
       اتغيّر في جدول roles مايتطلبش تحديث في الفرونت. */
    coalesce((
      select jsonb_agg(r.code order by r.name_ar)
      from public.user_roles ur
      join public.roles r on r.id = ur.role_id
      where ur.profile_id = p.id
    ), '[]'::jsonb)                         as roles,

    /* الاستثناءات كخريطة {permission_key: bool}. bool مش نص، لأن الشاشة
       بتقارن بـ === true وهي بتقرر تعمل grant ولا deny. */
    coalesce((
      select jsonb_object_agg(up.permission_key, up.effect = 'grant')
      from public.user_permissions up
      where up.profile_id = p.id
    ), '{}'::jsonb)                         as overrides

  from public.profiles p
  left join public.employees e on e.id = p.employee_id;

comment on view public.v_ui_users is
  'قائمة المستخدمين للشاشة: الحساب + دوره + استثناءاته + الموظف المرتبط.';

grant select on public.v_ui_users to authenticated;

-- ---------------------------------------------------------------------------
-- rpc_set_profile_employee — ربط/فك ربط حساب بموظف، بصلاحية إدارة المستخدمين.
-- ---------------------------------------------------------------------------
create or replace function public.rpc_set_profile_employee(
  p_profile  uuid,
  p_employee uuid default null,
  p_reason   text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_before public.profiles;
  v_after  public.profiles;
begin
  perform public.fn_require('system.user.manage');

  select * into v_before from public.profiles where id = p_profile;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'profile');
  end if;

  if coalesce(btrim(coalesce(p_reason, '')), '') = '' then
    perform public.fn_raise('E_REASON_REQUIRED');
  end if;

  -- تسجيل دخول واحد لكل موظف: حسابين على نفس الموظف بيخلّوا «مين عمل الحركة»
  -- ملتبس في سجل التعديلات.
  if p_employee is not null then
    if not exists (select 1 from public.employees where id = p_employee) then
      perform public.fn_raise('E_NOT_FOUND', 'employee');
    end if;
    if exists (
      select 1 from public.profiles
      where employee_id = p_employee and id <> p_profile
    ) then
      perform public.fn_raise('E_EMPLOYEE_HAS_LOGIN');
    end if;
  end if;

  update public.profiles
     set employee_id = p_employee,
         updated_at  = now()
   where id = p_profile
  returning * into v_after;

  perform public.fn_audit(
    'set_employee',
    'profiles',
    p_profile::text,
    to_jsonb(v_before),
    to_jsonb(v_after),
    p_reason
  );

  return to_jsonb(v_after);
end;
$$;

grant execute on function public.rpc_set_profile_employee(uuid, uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- label_settings — مقاسات الليبل، صف واحد للشركة الواحدة.
-- ---------------------------------------------------------------------------
create table if not exists public.label_settings (
  id             integer primary key default 1 check (id = 1),
  label_w_mm     numeric(6, 2) not null default 50,
  label_h_mm     numeric(6, 2) not null default 30,
  per_row        integer not null default 3,
  show_customer  boolean not null default true,
  show_model     boolean not null default true,
  show_colour    boolean not null default true,
  show_quantity  boolean not null default true,
  show_order     boolean not null default true,
  barcode_height integer not null default 38,
  updated_at     timestamptz not null default now(),
  updated_by     uuid references public.profiles(id)
);

insert into public.label_settings (id) values (1) on conflict (id) do nothing;

alter table public.label_settings enable row level security;
grant select on public.label_settings to authenticated;

drop policy if exists read_label_settings on public.label_settings;
/* Anyone signed in may read the paper sizes: they are print geometry, not
   business data, and every screen that prints a label needs them. Gating the
   read on dashboard.view made printLabelSheet fall back to the defaults for a
   foreman, so the sheet printed at 50×30 while the settings screen said 60×40
   and nothing looked wrong. */
create policy read_label_settings on public.label_settings
  for select to authenticated using (true);

drop policy if exists write_label_settings on public.label_settings;
create policy write_label_settings on public.label_settings
  for all to authenticated
  using (public.has_permission('system.settings.manage'))
  with check (public.has_permission('system.settings.manage'));

create or replace function public.rpc_save_label_settings(p_patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_before public.label_settings;
  v_after  public.label_settings;
begin
  perform public.fn_require('system.settings.manage');

  select * into v_before from public.label_settings where id = 1;

  update public.label_settings
     set label_w_mm = coalesce(nullif(p_patch ->> 'label_w_mm', '')::numeric, label_w_mm),
         label_h_mm = coalesce(nullif(p_patch ->> 'label_h_mm', '')::numeric, label_h_mm),
         per_row = coalesce(nullif(p_patch ->> 'per_row', '')::integer, per_row),
         show_customer = coalesce((p_patch ->> 'show_customer')::boolean, show_customer),
         show_model = coalesce((p_patch ->> 'show_model')::boolean, show_model),
         show_colour = coalesce((p_patch ->> 'show_colour')::boolean, show_colour),
         show_quantity = coalesce((p_patch ->> 'show_quantity')::boolean, show_quantity),
         show_order = coalesce((p_patch ->> 'show_order')::boolean, show_order),
         barcode_height = coalesce(nullif(p_patch ->> 'barcode_height', '')::integer, barcode_height),
         updated_at = now(),
         updated_by = auth.uid()
   where id = 1
  returning * into v_after;

  /* المقاسات اللي بتكسر الطبع: عرض صفر، أو عدد أعمدة صفر، بيخلّي الصفحة تفضي
     أو الليبل يطلع بره الورقة. بنرفضهم هنا مش في الشاشة بس. */
  if v_after.label_w_mm < 20 or v_after.label_w_mm > 210
     or v_after.label_h_mm < 10 or v_after.label_h_mm > 297 then
    perform public.fn_raise('E_INVALID', 'label size');
  end if;
  if v_after.per_row < 1 or v_after.per_row > 6 then
    perform public.fn_raise('E_INVALID', 'per_row');
  end if;
  if v_after.barcode_height < 20 or v_after.barcode_height > 120 then
    perform public.fn_raise('E_INVALID', 'barcode_height');
  end if;

  perform public.fn_audit(
    'save_label_settings',
    'label_settings',
    '1',
    to_jsonb(v_before),
    to_jsonb(v_after),
    null
  );

  return to_jsonb(v_after);
end;
$$;

grant execute on function public.rpc_save_label_settings(jsonb) to authenticated;
