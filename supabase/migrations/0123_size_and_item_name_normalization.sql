-- Sizes and fabric types are free text, so the same value was stored twice:
-- "xl" and "XL" became two different sizes in bundles, deliveries and returns,
-- and "وتر بروف" / "وتربروف" became two stock items for the same fabric.
-- The screens group by those values, so one garment split into two size columns
-- and one fabric into two balances.
--
-- 0118 already refuses a second item with the same name and fabric type; it
-- compares the text as typed, so the twin spellings slipped under it. This
-- migration normalises the text on write (then 0118's guard catches repeats)
-- and merges the twins that were created before it.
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

-- 2. Item name and fabric type ------------------------------------------------
-- The trigger runs before items_name_guard (alphabetically earlier), so the
-- guard compares the normalised text and a re-typed twin is refused.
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

-- 3. Merge the twins that already exist --------------------------------------
-- The pair key ignores spaces inside the fabric type: "كحلي / وتر بروف" and
-- "كحلي / وتربروف" are the same fabric typed twice, while genuinely different
-- types (قطن vs وتر بروف) keep separate items.
-- Merge first: normalising the type of a twin would collide with its keeper and
-- trip items_name_guard. Merging is a reference move plus a delete, so the
-- guard (insert/update of name or fabric_type) never sees the collision.
do $$
declare
  v_dup record;
begin
  for v_dup in
    select id, keep_id, name, fabric_type, created_at
      from (select id, name, fabric_type, created_at,
                   row_number() over (
                     partition by lower(btrim(name)),
                                replace(lower(btrim(coalesce(fabric_type, ''))), ' ', '')
                     order by created_at, id) as rn,
                   first_value(id) over (
                     partition by lower(btrim(name)),
                                  replace(lower(btrim(coalesce(fabric_type, ''))), ' ', '')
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

-- 4. One spelling per fabric, ignoring spaces --------------------------------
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
