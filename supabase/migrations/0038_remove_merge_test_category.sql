-- Removes the category created while verifying the 0036 fix on the live app.
-- Guarded: only deletes when nothing references it.
do $$
declare
  v_id uuid;
begin
  select id into v_id
    from public.expense_categories
   where name_ar = 'بند تجريبي للدمج'
   limit 1;

  if v_id is null then
    raise notice 'test category not present, nothing to do';
    return;
  end if;

  if exists (select 1 from public.expenses where category_id = v_id) then
    raise notice 'test category is in use, leaving it alone';
    return;
  end if;

  delete from public.expense_categories where id = v_id;
  raise notice 'removed test category %', v_id;
end $$;
