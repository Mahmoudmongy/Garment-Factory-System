-- =============================================================================
-- سجل الأخطاء اليومي.
--
-- المشكلة اللي بيحلها: المستخدم في المصنع بيقول «ظهر خطأ» ومش بيقول إيه،
-- واللي بيصلّح بيقعد يخمّن. الكود بيبعت رسالة عربية مفهومة للمستخدم (صح)،
-- لكن النص الخام — كود الخطأ والشاشة والمستخدم — بيضيع في الكونسول بتاع
-- جهاز حد تاني.
--
-- الجدول ده بيستقبل الأخطاء أول ما تحصل، والمصنع بيراجعها كل يوم.
--
-- قرارات:
--   • مفيش تفاصيل حرة (detail) بتتخزّن زي ما هي: ممكن تحتوي بيانات عميل.
--     بنخزّن الكود والشاشة ونوع العملية بس — كفاية للتصحيح.
--   • التكرار بيتجمّع: نفس (الكود + الشاشة + العملية) بيزوّد العدّاد بدل ما
--     يعمل صف جديد كل مرة، عشان الخطأ اللي بيحصل ٢٠٠ مرة في اليوم ما يغرقش
--     السجل.
--   • الإدراج من عميل عادي: مفيش صلاحية خاصة مطلوبة — أي مستخدم داخل ممكن
--     يسجّل خطأ. أي حد يقدر يعمل ده أصلاً بالـconsole، والبديل (سكوت) أسوأ.
--     القراءة بس محتاجة audit.view.
-- =============================================================================

create table if not exists public.app_errors (
  id            uuid primary key default gen_random_uuid(),
  code          text not null,
  screen        text,
  operation     text,
  message_ar    text,
  occurrences   integer not null default 1,
  first_seen_at timestamptz not null default now(),
  last_seen_at  timestamptz not null default now(),
  resolved_at   timestamptz,
  resolved_by   uuid references public.profiles(id) on delete set null,
  created_at    timestamptz not null default now()
);

-- التجميع بيدوّر على صف مفتوح بنفس (الكود + الشاشة + العملية).
create index if not exists app_errors_open_idx
  on public.app_errors (code, coalesce(screen, ''), coalesce(operation, ''))
  where resolved_at is null;

create index if not exists app_errors_recent_idx
  on public.app_errors (last_seen_at desc);

alter table public.app_errors enable row level security;

-- القراءة لصاحب صلاحية التدقيق، وتشمل المالك (superuser بيتخطى has_permission).
drop policy if exists read_app_errors on public.app_errors;
create policy read_app_errors on public.app_errors
  for select to authenticated
  using (public.has_permission('audit.view'));

grant select on public.app_errors to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_log_app_error
--
-- بتتنادى من المتصفح أول ما خطأ يحصل. ما بترميش خطأ لو نفسها فشلت: تسجيل
-- خطأ مش أهم من العملية اللي المستخدم بيعملها.
-- -----------------------------------------------------------------------------
create or replace function public.rpc_log_app_error(
  p_code text,
  p_screen text default null,
  p_operation text default null,
  p_message_ar text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_code text := left(coalesce(nullif(btrim(p_code), ''), 'E_UNKNOWN'), 80);
  v_screen text := left(nullif(btrim(p_screen), ''), 80);
  v_op text := left(nullif(btrim(p_operation), ''), 80);
  v_msg text := left(nullif(btrim(p_message_ar), ''), 400);
  v_row public.app_errors;
begin
  if auth.uid() is null then
    return jsonb_build_object('logged', false);
  end if;

  update public.app_errors
     set occurrences = occurrences + 1,
         last_seen_at = now()
   where code = v_code
     and coalesce(screen, '') = coalesce(v_screen, '')
     and coalesce(operation, '') = coalesce(v_op, '')
     and resolved_at is null
  returning * into v_row;

  if v_row.id is null then
    insert into public.app_errors (code, screen, operation, message_ar)
    values (v_code, v_screen, v_op, v_msg)
    returning * into v_row;
  end if;

  return jsonb_build_object('logged', true, 'id', v_row.id, 'occurrences', v_row.occurrences);
end;
$$;

grant execute on function public.rpc_log_app_error(text, text, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- rpc_resolve_app_error — إخفاء الخطأ بعد ما اتصحح
-- -----------------------------------------------------------------------------
create or replace function public.rpc_resolve_app_error(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.app_errors;
begin
  perform public.fn_require('audit.view');

  update public.app_errors
     set resolved_at = now(), resolved_by = auth.uid()
   where id = p_id and resolved_at is null
  returning * into v_row;

  if v_row.id is null then
    perform public.fn_raise('E_NOT_FOUND', 'error row not found or already resolved');
  end if;

  return jsonb_build_object('resolved', true, 'id', v_row.id);
end;
$$;

grant execute on function public.rpc_resolve_app_error(uuid) to authenticated;
