-- ============================================================================
-- 0081 — الصنايعي بيسلّم، رئيس الصنايعية بيعتمد
--
-- 0080 حطّت البنية: حالة 'submitted' وجدول work_submissions. الهجرة دي بتفصل
-- المسار نفسه:
--
--   قبل:  الصنايعي يدوس «تسليم» → إيصال + أجر + status='received' (خطوة واحدة)
--   بعد:  الصنايعي يدوس «تسليم» → صف في work_submissions + status='submitted'
--         رئيس الصنايعية يعتمد  → إيصال + أجر + status='received'
--
-- rpc_receive_work بقت مسار رئيس الصنايعية (الاعتماد)، ونفس التوقيع زي قبل
-- عشان أي كود قديم يفضل شغّال. الصنايعي بقى بيستخدم rpc_submit_work الجديدة.
--
-- التمييز مبني على مين صاحب الشغل، مش على الصلاحية: نفس القاعدة اللي 0043
-- حطّتها. الصنايعي لو نادى rpc_receive_work على شغله هو، الدالة بتوجّهه
-- للتسليم وترفض — عشان ما يقدرش يعتمد شغله بنفسه.
-- ============================================================================

begin;

/* ---------------------------------------------------------------------------
   1. تسليم الصنايعي.

   بيسجّل التسليم بس. مفيش إيصال، مفيش أجر، مفيش مخزون. الحالة بتبقى
   'submitted' عشان الشنطة تخرج من «متاح» وتفضل في إيده لحد المراجعة.

   p_accepted هنا معناها «العدد اللي أنا سلّمته»، مش «المقبول» — القبول قرار
   رئيس الصنايعية. الاسم متسق مع rpc_receive_work عشان الكود يتشابه.
   --------------------------------------------------------------------------- */
create or replace function public.rpc_submit_work(
  p_assignment uuid,
  p_accepted   integer,
  p_rejected   integer default 0,
  p_rework     integer default 0,
  p_date       date default null,
  p_notes      text default null,
  p_key        text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_row    public.work_submissions;
  v_total  integer;
begin
  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  /* الشغل بتاعه هو؟ لو لأ، ده مش تسليم — ده اعتماد، وله دالة تانية. */
  if not exists (
    select 1 from public.profiles p
     where p.id = auth.uid() and p.employee_id = v_assign.employee_id
  ) then
    perform public.fn_raise('E_FORBIDDEN',
      'this is not your assignment — a foreman approves work with rpc_receive_work');
  end if;

  perform public.fn_require('production.self_submit');

  if v_assign.status <> 'open' then
    perform public.fn_raise('E_INVALID',
      case v_assign.status
        when 'submitted' then 'you already submitted this — waiting for approval'
        when 'received'  then 'this assignment was already approved'
        else 'this assignment is ' || v_assign.status
      end);
  end if;

  if coalesce(p_accepted, 0) < 0
     or coalesce(p_rejected, 0) < 0
     or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  /* نفس قاعدة الاستلام: مجموع الكميات لازم يساوي المسند بالظبط. الصنايعي
     بيقول سلّمت كام ورفضت كام ورجعت كام — والمجموع هو الشنطة كلها. */
  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'submitted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_accepted, 0) <= 0 then
    perform public.fn_raise('E_INVALID', 'submit at least one piece');
  end if;

  insert into public.work_submissions
    (assignment_id, submitted_qty, rejected_qty, rework_qty, submit_date, notes, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), coalesce(p_date, current_date), p_notes, auth.uid())
  returning * into v_row;

  /* 'submitted' مش 'open': الشنطة اتسلّمت، فمش متاحة لحد تاني، ومش معتمدة،
     فمش مستحقة فلوس. */
  update public.work_assignments set status = 'submitted' where id = p_assignment;

  perform public.fn_audit('submit', 'work_submissions', v_row.id::text, null, to_jsonb(v_row),
                          null, jsonb_build_object('assignment', p_assignment));

  return jsonb_build_object(
    'id', v_row.id,
    'assignment_id', p_assignment,
    'submitted_qty', v_row.submitted_qty,
    'status', 'submitted'
  );
end;
$$;

revoke all on function public.rpc_submit_work(uuid, integer, integer, integer, date, text, text)
  from public, anon;
grant execute on function public.rpc_submit_work(uuid, integer, integer, integer, date, text, text)
  to authenticated;

/* ---------------------------------------------------------------------------
   2. الاعتماد — rpc_receive_work بعد التعديل.

   نفس التوقيع. الفرق:
     - بترفض لو الشغل بتاع اللي بينادي (الصنايعي ما يعتمدش شغله).
     - بتقبل 'open' (رئيس الصنايعية استلم بنفسه، زي قبل) أو 'submitted'
       (الصنايعي سلّم، ورئيس الصنايعية بيراجع).
     - لو 'submitted'، بتقرا التسليم وتشيله بعد ما تحوّله لإيصال.

   الكميات اللي بتتسجل في الإيصال هي اللي رئيس الصنايعية قالها، مش اللي
   الصنايعي قالها. لو ما بعتش حاجة، بنستخدم اللي الصنايعي سلّمه.
   --------------------------------------------------------------------------- */
create or replace function public.rpc_receive_work(
  p_assignment uuid,
  p_accepted   integer,
  p_rejected   integer,
  p_rework     integer,
  p_date       date default null,
  p_reject_reasons jsonb default '[]'::jsonb,
  p_key        text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_sub    public.work_submissions;
  v_row    public.work_receipts;
  v_total  integer;
  v_amount numeric;
  v_r      jsonb;
  v_mine   boolean;
begin
  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  v_mine := exists (
    select 1 from public.profiles p
     where p.id = auth.uid() and p.employee_id = v_assign.employee_id
  );

  /* الصنايعي ما بيعتمدش شغله. لو حاول، بنوجّهه للتسليم بدل ما نرفضه برسالة
     صلاحية غامضة — لأنه غالبًا ضغط زرار قديم. */
  if v_mine then
    perform public.fn_raise('E_FORBIDDEN',
      'you cannot approve your own work — submit it with rpc_submit_work');
  end if;

  perform public.fn_require('production.receive');

  if v_assign.status not in ('open', 'submitted') then
    perform public.fn_raise('E_INVALID',
      case v_assign.status
        when 'received'  then 'this assignment was already approved'
        when 'cancelled' then 'this assignment was cancelled'
        else 'this assignment is ' || v_assign.status
      end);
  end if;

  /* لو الصنايعي سلّم، التسليم لازم يكون موجود. الحالة بتقول 'submitted'،
     فغيابه تضارب في البيانات مش حالة عادية — بنوقف بدل ما نعتمد على العمياني. */
  if v_assign.status = 'submitted' then
    select * into v_sub from public.work_submissions where assignment_id = p_assignment;
    if not found then
      perform public.fn_raise('E_INVALID',
        'assignment is marked submitted but no submission record exists');
    end if;
  end if;

  if coalesce(p_accepted, 0) < 0
     or coalesce(p_rejected, 0) < 0
     or coalesce(p_rework, 0) < 0 then
    perform public.fn_raise('E_INVALID', 'quantities cannot be negative');
  end if;

  v_total := coalesce(p_accepted, 0) + coalesce(p_rejected, 0) + coalesce(p_rework, 0);
  if v_total <> v_assign.quantity then
    perform public.fn_raise('E_QUANTITY_MISMATCH',
      'accepted + rejected + rework must equal ' || v_assign.quantity);
  end if;

  if coalesce(p_rejected, 0) > 0
     and jsonb_array_length(coalesce(p_reject_reasons, '[]'::jsonb)) = 0 then
    perform public.fn_raise('E_REQUIRED', 'pick a reject reason');
  end if;

  /* الأجر بيتحسب هنا بس — أول لحظة الشغل بقت مستحق. */
  v_amount := public.fn_receipt_amount(
    v_assign.employee_id, v_assign.stage_code, coalesce(p_accepted, 0),
    coalesce(p_date, current_date));

  insert into public.work_receipts
    (assignment_id, accepted, rejected, rework, amount, receipt_date, created_by)
  values
    (p_assignment, coalesce(p_accepted, 0), coalesce(p_rejected, 0),
     coalesce(p_rework, 0), v_amount, coalesce(p_date, current_date), auth.uid())
  returning * into v_row;

  for v_r in select * from jsonb_array_elements(coalesce(p_reject_reasons, '[]'::jsonb))
  loop
    if coalesce((v_r ->> 'qty')::integer, 0) > 0 then
      insert into public.work_receipt_rejects (receipt_id, reason_code, qty)
      values (v_row.id, v_r ->> 'reason_code', (v_r ->> 'qty')::integer)
      on conflict (receipt_id, reason_code)
        do update set qty = public.work_receipt_rejects.qty + excluded.qty;
    end if;
  end loop;

  /* التسليم خلص دوره. مسحه مش فقدان بيانات — اتحوّل لإيصال، والإيصال هو
     السجل الدائم، وفيه الكميات المعتمدة والأجر. */
  if v_sub.id is not null then
    delete from public.work_submissions where id = v_sub.id;
  end if;

  update public.work_assignments set status = 'received' where id = p_assignment;

  perform public.fn_audit('receive', 'work_receipts', v_row.id::text, null, to_jsonb(v_row));
  return jsonb_build_object('id', v_row.id, 'amount', v_amount, 'bonus', 0,
                            'submitted_by_worker', v_sub.id is not null);
end;
$$;

revoke all on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text)
  from public, anon;
grant execute on function public.rpc_receive_work(uuid, integer, integer, integer, date, jsonb, text)
  to authenticated;

/* ---------------------------------------------------------------------------
   3. رفض التسليم — الشغل بيرجع للصنايعي.

   من غير الدالة دي، التسليم المرفوض بيقعد في الطابور للأبد أو لازم حد يلغي
   الاستحقاق ويعمل واحد جديد — وده بيمسح أثر إن الصنايعي سلّم فعلًا.

   الرفض بيرجّع الحالة 'open' ويمسح التسليم، فالصنايعي يسلّم تاني بعد التصحيح.
   --------------------------------------------------------------------------- */
create or replace function public.rpc_reject_submission(
  p_assignment uuid,
  p_reason     text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assign public.work_assignments;
  v_sub    public.work_submissions;
begin
  perform public.fn_require('production.receive');

  select * into v_assign from public.work_assignments where id = p_assignment;
  if not found then
    perform public.fn_raise('E_NOT_FOUND', 'assignment not found');
  end if;

  if v_assign.status <> 'submitted' then
    perform public.fn_raise('E_INVALID', 'only a submitted assignment can be rejected');
  end if;

  if coalesce(btrim(p_reason), '') = '' then
    perform public.fn_raise('E_REQUIRED', 'a reason is required to send work back');
  end if;

  select * into v_sub from public.work_submissions where assignment_id = p_assignment;

  delete from public.work_submissions where assignment_id = p_assignment;
  update public.work_assignments set status = 'open' where id = p_assignment;

  perform public.fn_audit('reject_submission', 'work_assignments', p_assignment::text,
                          to_jsonb(v_sub), null, p_reason, null);

  return jsonb_build_object('assignment_id', p_assignment, 'status', 'open');
end;
$$;

revoke all on function public.rpc_reject_submission(uuid, text) from public, anon;
grant execute on function public.rpc_reject_submission(uuid, text) to authenticated;

commit;
