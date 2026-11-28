-- 037 — saving a stage template must reach functions that exist.
--
-- db.js used to route rpc_save_stage_template to a friendly Arabic excuse, and
-- the screen kept the button. Pressing it produced "العملية دي مش موجودة في
-- النظام" and the operator lost whatever he had typed. The v2 contract is three
-- calls: create the template, rename it, then replace its stages.
--
-- This guards the three names the screen now sends, so a rename that only
-- touches one file fails here rather than on the factory floor.
begin;
select plan(4);

select ok(
  to_regprocedure('public.rpc_create_workflow_template(text,uuid,text)') is not null,
  'إنشاء قالب مرحلي موجود');
select ok(
  to_regprocedure('public.rpc_rename_workflow_template(uuid,text,text)') is not null,
  'تغيير اسم القالب موجود');
select ok(
  to_regprocedure('public.rpc_set_template_stages(uuid,jsonb,text)') is not null,
  'استبدال مراحل القالب موجود');

-- The three functions require production.order.create, so the probe runs as a
-- super_admin. Anything less fails with E_FORBIDDEN and would test the
-- permission check instead of the argument shape.
insert into auth.users (id, email)
values ('73737373-7373-7373-7373-737373737373', 'tst_tpl_save@local')
on conflict (id) do nothing;
insert into public.profiles (id, username, display_name)
values ('73737373-7373-7373-7373-737373737373', 'tst_tpl_save', 'مدير')
on conflict (id) do nothing;
delete from public.user_roles where profile_id = '73737373-7373-7373-7373-737373737373';
insert into public.user_roles (profile_id, role_id)
select '73737373-7373-7373-7373-737373737373', r.id
  from public.roles r where r.code = 'super_admin'
on conflict do nothing;

select set_config('request.jwt.claims',
  '{"sub":"73737373-7373-7373-7373-737373737373","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub',
  '73737373-7373-7373-7373-737373737373', true);

-- The screen posts these keys; the function reads different ones. The mapping
-- lives in the JS, so this only proves the JSONB shape is what the body expects.
select lives_ok(
  $live$ select public.rpc_set_template_stages(
           (select id from public.workflow_templates order by created_at limit 1),
           '[{"stage_code":"zz_probe","name_ar":"probe","rate":1,"depends_on":[]}]'::jsonb);
         $live$,
  'استبدال المراحل بيقبل الشكل اللي الشاشة بتبعته'
);

select * from finish();
rollback;
