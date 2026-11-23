-- =============================================================================
-- إضافة بند مصروف جديد من شاشة المصروفات كانت بترمي:
--   ERROR: function public.rpc_add_expense_category(unknown) does not exist
--
-- السبب: rpc_add_expense_category(p_name, p_overhead, p_key) — p_overhead
-- بدون قيمة افتراضية، والواجهة بتبعت { p_name } بس. PostgREST بيبني نداء
-- بالوسائط المسمّاة، فالدالة اللي ناقصها وسيط إجباري مش بتتلاقى أصلاً.
--
-- الإصلاح في القاعدة مش في الواجهة، لأن أي عميل تاني (موبايل، سكربت، نداء
-- يدوي) هيلاقي نفس المشكلة. الوسيط بقى له default، فنداء باسم واحد شغال.
--
-- is_overhead = true هو الافتراضي الصح: بند المصروف الجديد بيبدأ عام
-- (بيتوزّع على الأوامر)، وده نفس اللي الجسم الأصلي بيعمله في
-- coalesce(p_overhead, true) — فمفيش تغيير في السلوك الفعلي.
--
-- Postgres مفيهاش ALTER FUNCTION ... SET DEFAULT، فالدالة بتتعاد بنفس جسمها
-- من 0009. لو الجسم اتغيّر هناك، لازم يتغيّر هنا كمان.
-- =============================================================================

create or replace function public.rpc_add_expense_category(
  p_name text,
  p_overhead boolean default true,
  p_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_hash text := public.fn_request_hash(jsonb_build_object('name', p_name, 'overhead', p_overhead));
  v_prev jsonb;
  v_row  public.expense_categories;
  v_out  jsonb;
begin
  perform public.fn_require('expense.create');

  if coalesce(btrim(p_name), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'category name is required');
  end if;

  v_prev := public.fn_replay('rpc_add_expense_category', p_key, v_hash);
  if v_prev is not null then
    return v_prev;
  end if;

  if exists (select 1 from public.expense_categories
              where lower(btrim(name_ar)) = lower(btrim(p_name))) then
    perform public.fn_raise('E_DUPLICATE', 'this category already exists');
  end if;

  insert into public.expense_categories (code, name_ar, is_overhead)
  values (public.fn_next_code('CAT', 2), btrim(p_name), coalesce(p_overhead, true))
  returning * into v_row;

  v_out := jsonb_build_object('code', v_row.code, 'id', v_row.id, 'name_ar', v_row.name_ar);
  perform public.fn_audit('insert', 'expense_categories', v_row.id::text, null, to_jsonb(v_row));
  perform public.fn_remember('rpc_add_expense_category', p_key, v_hash, v_out);
  return v_out;
end;
$$;

grant execute on function public.rpc_add_expense_category(text, boolean, text) to authenticated;
