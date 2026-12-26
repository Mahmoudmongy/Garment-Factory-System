-- اسم المصنع والشعار كانوا مكتوبين في الكود: «نظام المصنع» في القائمة وشاشة
-- الدخول، و«مصنع الملابس» في رؤوس كشوف الحساب والطباعة. أي تغيير كان محتاج
-- تعديل كود ونشر. بقوا صف واحد في قاعدة البيانات، بيتقرأ قبل رسم شاشة الدخول،
-- فالقائمة والدخول وكشوف الحساب والطباعة كلهم بيقروا من نفس المكان.
--
-- الشعار متخزّن كـdata URL مش في Storage: كشوف الحساب بتترسم على canvas
-- وبتتحوّل PDF جوه المتصفح، وصورة من نطاق تاني بتلوّث الـcanvas فتمنع التصدير
-- إلا لو CORS مضبوط. الـdata URL بتتحقن في الصورة والـcanvas مباشرة وبتشتغل
-- أوفلاين كمان. الحد 400KB بعد تصغير الشاشة للصورة على 512 بكسل.
-- ---------------------------------------------------------------------------

-- الشاشة الجديدة بتاخد صلاحية رؤية زي باقي الشاشات، وبتتوزّع على كل دور
-- عنده صلاحية تعديل الإعدادات أصلًا — مفيش منح جديد لحد.
insert into public.permissions (key, module, description_ar) values
  ('screen.settings.view', 'screen', 'رؤية شاشة إعدادات المصنع')
on conflict (key) do update
set module = excluded.module, description_ar = excluded.description_ar;

insert into public.role_permissions (role_id, permission_key)
select distinct rp.role_id, 'screen.settings.view'
  from public.role_permissions rp
 where rp.permission_key = 'system.settings.manage'
on conflict do nothing;

create table if not exists public.brand_settings (
  id              integer primary key default 1 check (id = 1),
  factory_name    text,
  logo_data_url   text,
  logo_updated_at timestamptz,
  updated_at      timestamptz not null default now(),
  updated_by      uuid references public.profiles(id),
  constraint brand_settings_name_len check (
    factory_name is null or (length(btrim(factory_name)) between 2 and 60)
  ),
  constraint brand_settings_logo_shape check (
    logo_data_url is null
    or logo_data_url ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$'
  )
);

insert into public.brand_settings (id) values (1) on conflict (id) do nothing;

alter table public.brand_settings enable row level security;
grant select on public.brand_settings to anon, authenticated, service_role;

/* القراءة مفتوحة للزائر قبل الدخول: شاشة الدخول نفسها بتعرض الاسم والشعار،
   والصف ده مش بيانات تشغيل — اسم وشعار بس. */
drop policy if exists read_brand_settings on public.brand_settings;
create policy read_brand_settings on public.brand_settings
  for select to anon, authenticated using (true);

drop policy if exists write_brand_settings on public.brand_settings;
create policy write_brand_settings on public.brand_settings
  for all to authenticated
  using (public.has_permission('system.settings.manage'))
  with check (public.has_permission('system.settings.manage'));

create or replace function public.rpc_save_brand_settings(
  p_factory_name text default null,
  p_logo_data_url text default null,
  p_clear_logo boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name text := nullif(btrim(coalesce(p_factory_name, '')), '');
  v_logo text := nullif(p_logo_data_url, '');
  v_row  public.brand_settings;
begin
  perform public.fn_require('system.settings.manage');

  /* اسم فاضي معناه «رجّع الافتراضي»، مش اسم من حرفين. السطر الجديد في الاسم
     بيكسر عنوان المستند والـcanvas، فبيترفض هنا مش في الشاشة بس. */
  if v_name is not null
     and (length(v_name) < 2 or length(v_name) > 60 or v_name ~ '[\n\r\t]') then
    perform public.fn_raise('E_INVALID', 'factory name');
  end if;

  if v_logo is not null and (
       length(v_logo) > 400000
       or v_logo !~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$'
     ) then
    perform public.fn_raise('E_INVALID', 'logo');
  end if;

  update public.brand_settings
     set factory_name    = case when p_factory_name is null then factory_name else v_name end,
         logo_data_url   = case when p_clear_logo then null
                                when v_logo is null then logo_data_url
                                else v_logo end,
         logo_updated_at = case when p_clear_logo or v_logo is not null
                                then now() else logo_updated_at end,
         updated_at      = now(),
         updated_by      = auth.uid()
   where id = 1
  returning * into v_row;

  return jsonb_build_object(
    'factory_name', v_row.factory_name,
    'logo_data_url', v_row.logo_data_url
  );
end $$;

revoke all on function public.rpc_save_brand_settings(text, text, boolean) from public;
-- service_role محتاج التنفيذ زي باقي الـRPCs (فحص 020_rpc_access_control)،
-- والزائر مالوش: صلاحية الإعدادات بتتفحص جوه الدالة كمان.
grant execute on function public.rpc_save_brand_settings(text, text, boolean)
  to authenticated, service_role;
