-- المالك طلب حذف سجلين تجريبيين: حساب الدخول `m.mahmoud` والصنايعي
-- «محمد محمود» (`EMP0001`). الاتنين نسخ من نفس الشخص في بيانات العرض،
-- ومش جزء من أي سيناريو في النظام.
--
-- الترتيب مش اختياري: `profiles.id` بيشاور على `auth.users.id` بـ`on delete
-- cascade`، فحذف صف `auth.users` بيسحب صف البروفايل معاه، وبيسحب معاه
-- `user_roles` و`user_permissions` (الاتنين cascade على `profiles`). حذف
-- البروفايل لوحده كان هيسيب حساب دخول شغّال من غير بروفايل: يقدر يعمل login
-- و`meta()` يرجع `E_NO_SESSION`.
--
-- الحذف بالاسم مش بالمعرّف: المعرّفات اتولدت منفصلة في كل مشروع، فاللي
-- بيميّز السطرين هو الاسم. ولو الاسم اتغيّر في مشروع تاني، الهجرة بتسيب
-- السطر بدل ما تحذف بالغلط — الحذف مش رجوع فيه.
--
-- التبعيات: `work_assignments` و`worker_payments` بيمنعوا الحذف (no action)،
-- فالهجرة بتتأكد إنهم فاضيين قبل الحذف بدل ما تفشل في نص الطريق.

do $$
declare
  v_employee uuid;
  v_profile  uuid;
begin
  select id into v_employee
    from public.employees
   where full_name = 'محمد محمود'
   limit 1;

  if v_employee is not null
     and (exists (select 1 from public.work_assignments where employee_id = v_employee)
          or exists (select 1 from public.worker_payments where employee_id = v_employee)) then
    raise notice 'skipping worker % — still has production or payment rows', v_employee;
    v_employee := null;
  end if;

  if v_employee is not null then
    delete from public.employees where id = v_employee;
    raise notice 'deleted demo worker %', v_employee;
  end if;

  select id into v_profile from public.profiles where username = 'm.mahmoud' limit 1;
  if v_profile is not null then
    delete from auth.users where id = v_profile;
    raise notice 'deleted demo login %', v_profile;
  end if;
end $$;
