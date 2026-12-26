-- اسم المصنع والشعار بقوا صف في قاعدة البيانات بدل نص ثابت في الكود.
-- الخطورة الحقيقية مش الشكل: الشعار بيتحقن في كشف الحساب اللي بيتحوّل PDF،
-- فأي حاجة مش صورة معروفة (نص، سكربت، صورة عملاقة) لازم تترفض عند الحفظ.
begin;
select plan(7);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is((select factory_name from public.brand_settings where id = 1), null,
  'the branding row starts empty so the screens keep their built-in names');

select is(
  public.rpc_save_brand_settings('مصنع النور للملابس', null) ->> 'factory_name',
  'مصنع النور للملابس',
  'the new factory name is stored');

select is(
  (select factory_name from public.brand_settings where id = 1),
  'مصنع النور للملابس',
  'the name is read back from the same single row');

select is(
  public.rpc_save_brand_settings(null, 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==') ->> 'logo_data_url',
  'data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==',
  'a png data URL is accepted as the logo');

select is(
  (select factory_name from public.brand_settings where id = 1),
  'مصنع النور للملابس',
  'saving the logo alone does not wipe the name');

select throws_ok(
  $$ select public.rpc_save_brand_settings('<script>alert(1)</script>', 'javascript:alert(1)') $$,
  'P0001', 'logo',
  'anything that is not a png/jpeg/webp data URL is refused');

select throws_ok(
  $$ select public.rpc_save_brand_settings(E'مصنع\nالنور', null) $$,
  'P0001', 'factory name',
  'a name with a line break is refused: it breaks the document title and the canvas header');

select * from finish();
rollback;
