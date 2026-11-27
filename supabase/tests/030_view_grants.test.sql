-- 030 — كل view في public لازم تكون مقروءة بدور authenticated.
--
-- العَرَض اللي الملف ده بيمنعه: 0073 عملت v_ui_cut_orders من غير grant،
-- فالأدمن نفسه أخد 403 على Supabase البعيد. وكل الاختبارات التانية عدّت،
-- لأنها بتشتغل بدور الـowner (postgres) والـowner بيتخطى فحص الصلاحيات —
-- فالعيب بيبان في الإنتاج بس.
--
-- الاختبار بيدور على الـviews نفسها بدل ما يعدّ الـgrants في الملفات:
-- قائمة صلاحيات مكتوبة بالإيد بتتنسى، أما استعلام على pg_class بيشوف
-- الواقع. أي view جديدة تتضاف من غير grant هتفشّل السويت دي.
begin;
select plan(2);

-- الـview اللي اتسببت في العيب، متأكدين منها بالاسم.
select is(
  has_table_privilege('authenticated', 'public.v_ui_cut_orders', 'SELECT'),
  true,
  'v_ui_cut_orders مقروءة بدور authenticated'
);

-- والقاعدة العامة: مفيش view في public من غير صلاحية قراءة.
select is(
  (select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
     from pg_class c
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind = 'v'
      and not has_table_privilege('authenticated', c.oid, 'SELECT')),
  '',
  'مفيش أي view في public من غير grant لـauthenticated'
);

select * from finish();
rollback;
