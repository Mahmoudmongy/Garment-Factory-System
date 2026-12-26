-- Sizes and item names are free text, so the same value was stored twice:
-- "xl" and "XL" became two different sizes in bundles, deliveries and returns,
-- and "وتر بروف" / "وتربروف" became two stock items for the same fabric.
-- The screens group by these values, so one garment split into two size columns
-- and one fabric into two balances.
--
-- Fix the stored values once, then keep them canonical at write time:
--   * sizes: upper(btrim(...))
--   * item name / fabric type: collapse inner whitespace, and reuse the fabric
--     type the catalogue already uses (space-insensitive), so a second spelling
--     cannot create a twin fabric.
-- ---------------------------------------------------------------------------

-- 1. Sizes -------------------------------------------------------------------
create or replace function public.fn_normalize_bundle_size()
returns trigger
language plpgsql
as $$
begin
  if new.size is not null then
    new.size := upper(btrim(new.size));
  end if;
  return new;
end;
$$;

drop trigger if exists bundles_normalize_size on public.bundles;
create trigger bundles_normalize_size
  before insert or update of size on public.bundles
  for each row execute function public.fn_normalize_bundle_size();

drop trigger if exists delivery_lines_normalize_size on public.delivery_lines;
create trigger delivery_lines_normalize_size
  before insert or update of size on public.delivery_lines
  for each row execute function public.fn_normalize_bundle_size();

drop trigger if exists customer_return_lines_normalize_size on public.customer_return_lines;
create trigger customer_return_lines_normalize_size
  before insert or update of size on public.customer_return_lines
  for each row execute function public.fn_normalize_bundle_size();

update public.bundles set size = upper(btrim(size))
 where size <> upper(btrim(size));
update public.delivery_lines set size = upper(btrim(size))
 where size <> upper(btrim(size));
update public.customer_return_lines set size = upper(btrim(size))
 where size <> upper(btrim(size));

-- 2. Items: one spelling per fabric type --------------------------------------
create or replace function public.fn_items_canonical()
returns trigger
language plpgsql
as $$
declare
  v_known text;
begin
  new.name := regexp_replace(btrim(new.name), '\s+', ' ', 'g');

  if coalesce(btrim(new.fabric_type), '') <> '' then
    new.fabric_type := regexp_replace(btrim(new.fabric_type), '\s+', ' ', 'g');
    select i.fabric_type into v_known
      from public.items i
     where lower(replace(i.fabric_type, ' ', '')) = lower(replace(new.fabric_type, ' ', ''))
       and (new.id is null or i.id <> new.id)
     order by i.created_at, i.id
     limit 1;
    if v_known is not null then
      new.fabric_type := v_known;
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists items_canonical on public.items;
create trigger items_canonical
  before insert or update of name, fabric_type on public.items
  for each row execute function public.fn_items_canonical();

-- Existing fabric types: keep the oldest spelling of each, ignoring spaces.
update public.items i
   set fabric_type = c.keep
  from (select id,
               first_value(fabric_type) over (
                 partition by lower(replace(btrim(fabric_type), ' ', ''))
                 order by created_at, id) as keep
          from public.items
         where coalesce(btrim(fabric_type), '') <> '') c
 where c.id = i.id
   and i.fabric_type is distinct from c.keep;

-- 3. Merge items that only differ by spelling --------------------------------
do $$
declare
  v_dup record;
begin
  for v_dup in
    select id, keep_id, name, fabric_type, created_at
      from (select id, name, fabric_type, created_at,
                   row_number() over (
                     partition by lower(btrim(name)), lower(btrim(coalesce(fabric_type, '')))
                     order by created_at, id) as rn,
                   first_value(id) over (
                     partition by lower(btrim(name)), lower(btrim(coalesce(fabric_type, '')))
                     order by created_at, id) as keep_id
              from public.items) x
     where rn > 1
  loop
    update public.fabric_movement_lines set item_id = v_dup.keep_id where item_id = v_dup.id;
    update public.inventory_transactions set item_id = v_dup.keep_id where item_id = v_dup.id;
    update public.purchase_lines set item_id = v_dup.keep_id where item_id = v_dup.id;
    update public.purchase_return_lines set item_id = v_dup.keep_id where item_id = v_dup.id;
    update public.stock_adjustment_lines set item_id = v_dup.keep_id where item_id = v_dup.id;

    perform public.fn_audit('merge', 'items', v_dup.id::text, to_jsonb(v_dup),
                            jsonb_build_object('merged_into', v_dup.keep_id));
    delete from public.items where id = v_dup.id;
  end loop;
end;
$$;

create unique index if not exists items_name_fabric_uniq
  on public.items (lower(btrim(name)), lower(btrim(coalesce(fabric_type, ''))))
  where is_active;

-- 4. Refuse a second active item with the same name and fabric ----------------
-- Created after the merge above: while it runs, rows pass through states that
-- look duplicated, and only the finished catalogue must be unique.
create or replace function public.fn_items_no_duplicate()
returns trigger
language plpgsql
as $$
declare
  v_clash text;
begin
  select i.code into v_clash
    from public.items i
   where lower(btrim(i.name)) = lower(btrim(new.name))
     and lower(btrim(coalesce(i.fabric_type, ''))) = lower(btrim(coalesce(new.fabric_type, '')))
     and coalesce(i.is_active, true)
     and (new.id is null or i.id <> new.id)
   limit 1;

  if v_clash is not null then
    perform public.fn_raise('E_DUPLICATE',
      'الصنف ده موجود بالفعل بنفس الاسم ونوع القماش (' || v_clash || ')');
  end if;

  return new;
end;
$$;

drop trigger if exists items_no_duplicate on public.items;
create trigger items_no_duplicate
  before insert or update of name, fabric_type on public.items
  for each row execute function public.fn_items_no_duplicate();
