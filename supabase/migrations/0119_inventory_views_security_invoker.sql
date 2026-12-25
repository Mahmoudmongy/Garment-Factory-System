-- ============================================================================
-- 0119 — إعادة تفعيل security_invoker على تقارير المخزون
--
-- 0115 أعادت إنشاء v_customer_fabric وv_supply_stock بـcreate or replace،
-- ففقدتا خاصية security_invoker التي ضبطتها 0015. النتيجة أن الاستعلام كان
-- يعمل بصلاحية مالك الـview ويتجاوز RLS على inventory_transactions وitems.
-- هذا الملف يعيد الخاصية، ويترك الصلاحيات كما هي.
-- ============================================================================
begin;

alter view public.v_customer_fabric set (security_invoker = true);
alter view public.v_supply_stock set (security_invoker = true);

commit;
