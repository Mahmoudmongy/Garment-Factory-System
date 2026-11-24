-- Acceptance remediation: RPC least privilege, worker-pay isolation,
-- delivery line traceability, customer returns, and order costing.
-- This migration is intentionally atomic. It is applied only by the main-branch
-- migration workflow; PR validation runs it against disposable PostgreSQL.

BEGIN;

-- ---------------------------------------------------------------------------
-- Internal tables are never part of the browser API.
ALTER TABLE public.schema_migrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rpc_idempotency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.code_counters ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.schema_migrations, public.rpc_idempotency, public.code_counters
  FROM PUBLIC, anon, authenticated, service_role;

-- The foreman can assign and receive work, but must not manage payroll terms
-- or create worker payments. The application role is deliberately narrower
-- than the factory-owner and accountant roles.
DELETE FROM public.role_permissions rp
USING public.roles r
WHERE rp.role_id = r.id
  AND r.code = 'foreman'
  AND rp.permission_key IN ('worker.payroll.manage', 'worker.payment.create');

-- ---------------------------------------------------------------------------
-- Keep wage columns out of direct table reads. Safe, permission-aware views
-- below are the only read models that can return them.
REVOKE SELECT ON TABLE public.work_assignments FROM authenticated;
GRANT SELECT (id, bundle_id, stage_code, employee_id, quantity, assigned_at,
              status, cancelled_reason, created_by, created_at)
  ON TABLE public.work_assignments TO authenticated;

REVOKE SELECT ON TABLE public.work_receipts FROM authenticated;
GRANT SELECT (id, assignment_id, accepted, rejected, rework, receipt_date,
              created_by, created_at)
  ON TABLE public.work_receipts TO authenticated;

REVOKE SELECT ON TABLE public.production_order_stages FROM authenticated;
GRANT SELECT (order_id, seq, stage_code, name_ar, depends_on, due_date)
  ON TABLE public.production_order_stages TO authenticated;

REVOKE SELECT ON TABLE public.workflow_template_stages FROM authenticated;
GRANT SELECT (template_id, seq, stage_code, name_ar, depends_on)
  ON TABLE public.workflow_template_stages TO authenticated;

-- The worker's self-pay RPC needs a private, unfiltered source. It is not
-- granted to API roles; rpc_my_pay reads it as its SECURITY DEFINER owner.
CREATE OR REPLACE VIEW public.v_worker_due_internal
WITH (security_invoker = false) AS
SELECT e.id AS employee_id,
       e.code,
       e.full_name,
       public.fn_money(COALESCE(r.earned, 0::numeric)) AS earned_total,
       public.fn_money(COALESCE(p.paid, 0::numeric)) AS paid_total,
       public.fn_money(COALESCE(r.earned, 0::numeric) - COALESCE(p.paid, 0::numeric)) AS due_total
FROM public.employees e
LEFT JOIN LATERAL (
  SELECT sum(wr.amount) AS earned
  FROM public.work_receipts wr
  JOIN public.work_assignments wa ON wa.id = wr.assignment_id
  WHERE wa.employee_id = e.id
) r ON true
LEFT JOIN LATERAL (
  SELECT sum(wp.amount) AS paid
  FROM public.worker_payments wp
  WHERE wp.employee_id = e.id
) p ON true;

REVOKE ALL ON public.v_worker_due_internal FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rpc_my_pay()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_emp uuid;
  v_row record;
BEGIN
  IF auth.uid() IS NULL THEN
    PERFORM public.fn_raise('E_UNAUTHENTICATED', 'login required');
  END IF;

  SELECT p.employee_id INTO v_emp
  FROM public.profiles p
  WHERE p.id = auth.uid() AND p.is_active;

  IF v_emp IS NULL THEN
    PERFORM public.fn_raise('E_NO_EMPLOYEE', 'this login is not linked to an employee card');
  END IF;

  SELECT * INTO v_row
  FROM public.v_worker_due_internal
  WHERE employee_id = v_emp;

  RETURN jsonb_build_object(
    'employee_id', v_emp,
    'code', v_row.code,
    'earned_total', v_row.earned_total,
    'paid_total', v_row.paid_total,
    'due_total', v_row.due_total,
    'pay_basis', (public.fn_pay_term(v_emp, current_date, null)).pay_basis
  );
END;
$function$;

-- ---------------------------------------------------------------------------
-- Permission-aware read models. They run with the view owner so the browser
-- does not need SELECT on wage columns. Every sensitive value is masked or
-- the whole result is filtered using the caller's JWT permissions.
ALTER VIEW public.v_ui_workers SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_ui_workers AS
SELECT e.id,
       e.code,
       e.full_name,
       e.full_name AS name,
       e.job_title,
       e.department,
       e.phone,
       e.phone2,
       e.start_date,
       e.status,
       'worker'::text AS kind,
       e.status = 'active'::text AS is_active,
       e.craft_stages,
       CASE WHEN public.has_permission('worker.financial.view')
                  OR public.has_permission('worker.payroll.view')
            THEN COALESCE(w.earned, 0::numeric) ELSE NULL END AS earnings_total,
       CASE WHEN public.has_permission('worker.financial.view')
                  OR public.has_permission('worker.payroll.view')
            THEN COALESCE(w.earned, 0::numeric) - COALESCE(p.paid, 0::numeric)
            ELSE NULL END AS remaining_due,
       CASE WHEN public.has_permission('worker.financial.view')
                  OR public.has_permission('worker.payroll.view')
            THEN COALESCE(w.earned, 0::numeric) - COALESCE(p.paid, 0::numeric)
            ELSE NULL END AS balance,
       COALESCE(w.accepted, 0) AS accepted_total,
       COALESCE(w.rejected, 0) AS rejected_total,
       CASE WHEN public.has_permission('worker.financial.view')
                  OR public.has_permission('worker.payroll.view')
            THEN COALESCE(w.earned, 0::numeric) ELSE NULL END AS earned_total,
       CASE WHEN public.has_permission('worker.financial.view')
                  OR public.has_permission('worker.payroll.view')
            THEN COALESCE(p.paid, 0::numeric) ELSE NULL END AS paid_total,
       CASE WHEN public.has_permission('employee.view') THEN e.id_document_path ELSE NULL END
         AS id_document_path
FROM public.employees e
LEFT JOIN LATERAL (
  SELECT sum(wr.amount) AS earned,
         sum(wr.accepted)::integer AS accepted,
         sum(wr.rejected)::integer AS rejected
  FROM public.work_receipts wr
  JOIN public.work_assignments wa ON wa.id = wr.assignment_id
  WHERE wa.employee_id = e.id
) w ON true
LEFT JOIN LATERAL (
  SELECT sum(wp.amount) AS paid
  FROM public.worker_payments wp
  WHERE wp.employee_id = e.id
) p ON true
WHERE public.has_permission('employee.view')
   OR public.has_permission('worker.profile.view');

ALTER VIEW public.v_ui_assignments SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_ui_assignments AS
SELECT wa.id,
       wa.bundle_id,
       b.order_id,
       b.op_code AS bundle_code,
       wa.stage_code,
       s.name_ar AS stage_name,
       wa.employee_id,
       CASE WHEN public.has_permission('worker.profile.view')
                  OR public.has_permission('employee.view')
            THEN e.full_name ELSE NULL END AS employee_name,
       wa.quantity,
       CASE WHEN public.has_permission('worker.payroll.view') THEN wa.rate ELSE NULL END AS rate,
       CASE WHEN public.has_permission('worker.payroll.view') THEN wa.rate ELSE NULL END AS piece_rate,
       wa.assigned_at,
       wa.status,
       wa.cancelled_reason,
       wa.created_at,
       r.last_received_at AS received_at,
       COALESCE(r.accepted, 0) AS accepted_qty,
       COALESCE(r.rejected, 0) AS rejected_qty,
       COALESCE(r.rework, 0) AS rework_qty,
       CASE WHEN public.has_permission('worker.payroll.view')
            THEN COALESCE(r.amount, 0::numeric) ELSE NULL END AS wage_amount,
       r.reject_reason,
       r.last_received_at IS NOT NULL AS received
FROM public.work_assignments wa
JOIN public.bundles b ON b.id = wa.bundle_id
LEFT JOIN public.production_order_stages s
  ON s.order_id = b.order_id AND s.stage_code = wa.stage_code
LEFT JOIN public.employees e ON e.id = wa.employee_id
LEFT JOIN LATERAL (
  SELECT sum(wr.accepted)::integer AS accepted,
         sum(wr.rejected)::integer AS rejected,
         sum(wr.rework)::integer AS rework,
         sum(wr.amount) AS amount,
         max(wr.receipt_date)::timestamptz AS last_received_at,
         (
           SELECT string_agg(DISTINCT rr.name_ar, '، ')
           FROM public.work_receipt_rejects rrj
           JOIN public.reject_reasons rr ON rr.code = rrj.reason_code
           WHERE rrj.receipt_id = ANY (array_agg(wr.id))
         ) AS reject_reason
  FROM public.work_receipts wr
  WHERE wr.assignment_id = wa.id
) r ON true
WHERE public.has_permission('worker.payroll.view')
   OR public.has_permission('production.assignment.create');

ALTER VIEW public.v_ui_bundle_queue SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_ui_bundle_queue AS
SELECT b.id AS bundle_id,
       b.op_code AS bundle_code,
       b.op_code AS code,
       b.op_code AS barcode,
       b.order_id,
       o.code AS order_code,
       b.quantity,
       b.size,
       b.color AS colour,
       b.color AS colour_label,
       b.status AS bundle_status,
       s.stage_code,
       s.name_ar AS stage_name,
       s.seq AS stage_seq,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN s.rate ELSE NULL END AS rate,
       COALESCE((
         SELECT bool_and(COALESCE(done.accepted, 0::bigint) >= b.quantity)
         FROM unnest(COALESCE(s.depends_on, '{}'::text[])) dep(code)
         LEFT JOIN LATERAL (
           SELECT sum(wr.accepted) AS accepted
           FROM public.work_assignments wa
           JOIN public.work_receipts wr ON wr.assignment_id = wa.id
           WHERE wa.bundle_id = b.id AND wa.stage_code = dep.code
         ) done ON true
       ), true) AS deps_done,
       COALESCE((
         SELECT sum(wr.accepted) >= b.quantity
         FROM public.work_assignments wa
         JOIN public.work_receipts wr ON wr.assignment_id = wa.id
         WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code
       ), false) AS stage_done,
       (
         SELECT wa.id
         FROM public.work_assignments wa
         WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code AND wa.status = 'open'
         ORDER BY wa.assigned_at DESC
         LIMIT 1
       ) AS open_assignment_id,
       CASE WHEN public.has_permission('worker.profile.view')
                  OR public.has_permission('employee.view')
            THEN (
              SELECT e.full_name
              FROM public.work_assignments wa
              JOIN public.employees e ON e.id = wa.employee_id
              WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code AND wa.status = 'open'
              ORDER BY wa.assigned_at DESC
              LIMIT 1
            ) ELSE NULL END AS current_holder,
       EXISTS (
         SELECT 1 FROM public.work_assignments wa
         WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code AND wa.status = 'open'
       ) AS open_assignment,
       COALESCE((
         SELECT sum(wr.accepted)::integer
         FROM public.work_assignments wa
         JOIN public.work_receipts wr ON wr.assignment_id = wa.id
         WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code
       ), 0) AS accepted_qty,
       COALESCE((
         SELECT sum(wr.rejected)::integer
         FROM public.work_assignments wa
         JOIN public.work_receipts wr ON wr.assignment_id = wa.id
         WHERE wa.bundle_id = b.id AND wa.stage_code = s.stage_code
       ), 0) AS rejected_qty
FROM public.bundles b
JOIN public.production_orders o ON o.id = b.order_id
JOIN public.production_order_stages s ON s.order_id = b.order_id
WHERE b.status <> 'cancelled'
  AND (public.has_permission('production.assignment.create')
       OR public.has_permission('production.quality.approve'));

ALTER VIEW public.v_ui_order_stages SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_ui_order_stages AS
SELECT s.order_id,
       s.stage_code,
       s.stage_code AS code,
       s.seq,
       s.name_ar,
       s.name_ar AS stage_name,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN s.rate ELSE NULL END AS rate,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN s.rate ELSE NULL END AS piece_price,
       s.depends_on,
       s.due_date,
       COALESCE(r.accepted, 0) AS accepted,
       COALESCE(r.accepted, 0) AS accepted_qty,
       COALESCE(r.rejected, 0) AS rejected,
       COALESCE(r.rejected, 0) AS rejected_qty,
       COALESCE(r.rework, 0) AS rework,
       COALESCE(w.in_progress, 0) AS in_progress,
       COALESCE(w.in_progress, 0) AS in_flight_qty,
       COALESCE(cq.cut, 0) AS cut_quantity,
       CASE
         WHEN COALESCE(r.accepted, 0) = 0 AND COALESCE(w.in_progress, 0) = 0 THEN 'pending'
         WHEN COALESCE(w.in_progress, 0) > 0 THEN 'in_progress'
         ELSE 'done'
       END AS status,
       NOT EXISTS (
         SELECT 1
         FROM unnest(s.depends_on) d(d)
         WHERE NOT EXISTS (
           SELECT 1
           FROM public.work_receipts wr
           JOIN public.work_assignments wa ON wa.id = wr.assignment_id
           JOIN public.bundles b ON b.id = wa.bundle_id
           WHERE b.order_id = s.order_id AND wa.stage_code = d.d AND wr.accepted > 0
         )
       ) AS deps_done
FROM public.production_order_stages s
LEFT JOIN LATERAL (
  SELECT sum(wr.accepted)::integer AS accepted,
         sum(wr.rejected)::integer AS rejected,
         sum(wr.rework)::integer AS rework
  FROM public.work_receipts wr
  JOIN public.work_assignments wa ON wa.id = wr.assignment_id
  JOIN public.bundles bu ON bu.id = wa.bundle_id
  WHERE bu.order_id = s.order_id AND wa.stage_code = s.stage_code
) r ON true
LEFT JOIN LATERAL (
  SELECT sum(wa.quantity)::integer AS in_progress
  FROM public.work_assignments wa
  JOIN public.bundles bu ON bu.id = wa.bundle_id
  WHERE bu.order_id = s.order_id AND wa.stage_code = s.stage_code AND wa.status = 'open'
) w ON true
LEFT JOIN LATERAL (
  SELECT sum(b.quantity)::integer AS cut
  FROM public.bundles b
  WHERE b.order_id = s.order_id
) cq ON true
WHERE public.has_permission('production.order.view');

ALTER VIEW public.v_ui_template_stages SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_ui_template_stages AS
SELECT t.template_id,
       t.seq,
       t.stage_code,
       t.stage_code AS code,
       t.name_ar,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN t.rate ELSE NULL END AS rate,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN t.rate ELSE NULL END AS piece_price,
       t.depends_on,
       NOT EXISTS (
         SELECT 1 FROM public.workflow_template_stages o
         WHERE o.template_id = t.template_id AND t.stage_code = ANY (o.depends_on)
       ) AS is_final,
       t.stage_code <> 'sew' AS is_operations
FROM public.workflow_template_stages t
WHERE public.has_permission('production.order.view')
   OR public.has_permission('system.settings.manage');

ALTER VIEW public.v_template_stage_rates SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_template_stage_rates AS
SELECT template_id,
       stage_code,
       CASE WHEN public.has_permission('worker.payroll.manage')
                  OR public.has_permission('worker.payroll.view')
            THEN rate ELSE NULL END AS rate
FROM public.workflow_template_stages
WHERE public.has_permission('production.order.view')
   OR public.has_permission('system.settings.manage');

ALTER VIEW public.v_worker_balances SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_worker_balances AS
SELECT e.id AS employee_id,
       e.code,
       e.full_name,
       e.status,
       public.fn_money(COALESCE(sum(wr.amount), 0::numeric)) AS earnings_total,
       public.fn_money(COALESCE(sum(wr.amount), 0::numeric) - COALESCE((
         SELECT sum(wp.amount) FROM public.worker_payments wp WHERE wp.employee_id = e.id
       ), 0::numeric)) AS balance
FROM public.employees e
LEFT JOIN public.work_assignments wa ON wa.employee_id = e.id
LEFT JOIN public.work_receipts wr ON wr.assignment_id = wa.id
WHERE public.has_permission('worker.financial.view')
   OR public.has_permission('worker.payroll.view')
GROUP BY e.id, e.code, e.full_name, e.status;

ALTER VIEW public.v_worker_due SET (security_invoker = false);
CREATE OR REPLACE VIEW public.v_worker_due AS
SELECT *
FROM public.v_worker_due_internal
WHERE public.has_permission('worker.financial.view')
   OR public.has_permission('worker.payroll.view');

GRANT SELECT ON public.v_ui_workers, public.v_ui_assignments, public.v_ui_bundle_queue,
  public.v_ui_order_stages, public.v_ui_template_stages, public.v_template_stage_rates,
  public.v_worker_balances, public.v_worker_due TO authenticated;
REVOKE ALL ON public.v_ui_workers, public.v_ui_assignments, public.v_ui_bundle_queue,
  public.v_ui_order_stages, public.v_ui_template_stages, public.v_template_stage_rates,
  public.v_worker_balances, public.v_worker_due FROM PUBLIC, anon;

-- ---------------------------------------------------------------------------
-- The old bundle lookup was a broad, unguarded SECURITY DEFINER RPC. Keep its
-- implementation private and expose a permission-checked, rate-masked wrapper.
ALTER FUNCTION public.rpc_bundle_lookup(text) RENAME TO internal_bundle_lookup;

CREATE OR REPLACE FUNCTION public.rpc_bundle_lookup(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_result jsonb;
  v_stages jsonb;
BEGIN
  PERFORM public.fn_require('production.assignment.create');
  v_result := public.internal_bundle_lookup(p_code);

  IF NOT (public.has_permission('worker.payroll.manage')
          OR public.has_permission('worker.payroll.view'))
     AND jsonb_typeof(v_result -> 'stages') = 'array' THEN
    SELECT COALESCE(
      jsonb_agg((s.elem - 'rate' - 'piece_rate')
        || jsonb_build_object('rate', NULL, 'piece_rate', NULL)),
      '[]'::jsonb
    )
    INTO v_stages
    FROM jsonb_array_elements(v_result -> 'stages') AS s(elem);

    v_result := jsonb_set(v_result, '{stages}', v_stages, true);
  END IF;

  RETURN v_result;
END;
$function$;

-- Explicitly require an authenticated JWT and a live profile for permission
-- gated operations. has_permission remains the single permission authority.
CREATE OR REPLACE FUNCTION public.fn_require(p_key text)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    PERFORM public.fn_raise('E_UNAUTHENTICATED', 'login required');
  END IF;

  IF NOT public.has_permission(p_key) THEN
    PERFORM public.fn_raise('E_FORBIDDEN', 'permission denied: ' || p_key);
  END IF;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Delivery line detail and customer returns. Existing deliveries are preserved
-- as unallocated legacy lines; the new API blocks further line-level delivery
-- on those orders until the owner allocates their historical colour/size.
CREATE TABLE IF NOT EXISTS public.delivery_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL REFERENCES public.deliveries(id) ON DELETE RESTRICT,
  colour text,
  size text,
  quantity integer NOT NULL CHECK (quantity > 0),
  legacy_unallocated boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT delivery_lines_legacy_shape CHECK (
    (legacy_unallocated AND colour IS NULL AND size IS NULL)
    OR
    (NOT legacy_unallocated AND size IS NOT NULL AND btrim(size) <> '')
  )
);

CREATE UNIQUE INDEX IF NOT EXISTS delivery_lines_delivery_pair_uq
  ON public.delivery_lines (delivery_id, COALESCE(colour, ''), COALESCE(size, ''));

INSERT INTO public.delivery_lines (delivery_id, colour, size, quantity, legacy_unallocated)
SELECT d.id, NULL, NULL, d.quantity, true
FROM public.deliveries d
WHERE NOT EXISTS (
  SELECT 1 FROM public.delivery_lines dl WHERE dl.delivery_id = d.id
);

CREATE TABLE IF NOT EXISTS public.customer_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE,
  order_id uuid NOT NULL REFERENCES public.production_orders(id) ON DELETE RESTRICT,
  delivery_id uuid NOT NULL REFERENCES public.deliveries(id) ON DELETE RESTRICT,
  delivery_line_id uuid NOT NULL REFERENCES public.delivery_lines(id) ON DELETE RESTRICT,
  colour text,
  size text NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0),
  reason text NOT NULL CHECK (btrim(reason) <> ''),
  disposition text NOT NULL CHECK (disposition IN ('rework', 'scrap', 'stock')),
  returned_on date NOT NULL DEFAULT current_date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'void')),
  void_reason text,
  voided_by uuid,
  voided_at timestamptz,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT customer_returns_void_shape CHECK (
    (status = 'active' AND void_reason IS NULL AND voided_at IS NULL AND voided_by IS NULL)
    OR
    (status = 'void' AND void_reason IS NOT NULL AND btrim(void_reason) <> ''
      AND voided_at IS NOT NULL AND voided_by IS NOT NULL)
  )
);

CREATE UNIQUE INDEX IF NOT EXISTS customer_returns_idempotency_uq
  ON public.customer_returns (idempotency_key);
CREATE INDEX IF NOT EXISTS customer_returns_order_active_idx
  ON public.customer_returns (order_id, status, disposition);
CREATE INDEX IF NOT EXISTS customer_returns_delivery_line_idx
  ON public.customer_returns (delivery_line_id, status);

ALTER TABLE public.delivery_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_returns ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS delivery_lines_read ON public.delivery_lines;
CREATE POLICY delivery_lines_read ON public.delivery_lines
  FOR SELECT TO authenticated
  USING (public.has_permission('production.order.view'));

DROP POLICY IF EXISTS customer_returns_read ON public.customer_returns;
CREATE POLICY customer_returns_read ON public.customer_returns
  FOR SELECT TO authenticated
  USING (public.has_permission('production.order.view'));

REVOKE ALL ON TABLE public.delivery_lines, public.customer_returns FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.delivery_lines, public.customer_returns TO authenticated;

CREATE OR REPLACE VIEW public.v_ui_delivery_lines
WITH (security_invoker = true) AS
SELECT dl.id,
       dl.delivery_id,
       d.order_id,
       d.code AS delivery_code,
       d.delivery_date AS delivered_on,
       dl.colour,
       dl.size,
       dl.quantity,
       dl.legacy_unallocated,
       dl.created_at
FROM public.delivery_lines dl
JOIN public.deliveries d ON d.id = dl.delivery_id;

GRANT SELECT ON public.v_ui_delivery_lines TO authenticated;
REVOKE ALL ON public.v_ui_delivery_lines FROM PUBLIC, anon;

-- ---------------------------------------------------------------------------
-- Atomic, line-aware delivery. The order row lock serializes concurrent
-- deliveries and returns for the same order.
CREATE OR REPLACE FUNCTION public.rpc_create_delivery_lines(
  p_order uuid,
  p_lines jsonb,
  p_date date DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_key text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_order public.production_orders;
  v_delivery public.deliveries;
  v_hash text;
  v_prev jsonb;
  v_total integer;
  v_lines jsonb;
  v_result jsonb;
BEGIN
  PERFORM public.fn_require('production.delivery.create');

  IF nullif(btrim(COALESCE(p_key, '')), '') IS NULL THEN
    PERFORM public.fn_raise('E_IDEMPOTENCY_KEY_REQUIRED', 'delivery idempotency key is required');
  END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    PERFORM public.fn_raise('E_DELIVERY_LINES_REQUIRED', 'delivery lines must be a JSON array');
  END IF;
  IF jsonb_array_length(p_lines) = 0 THEN
    PERFORM public.fn_raise('E_DELIVERY_LINES_REQUIRED', 'at least one colour/size line is required');
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_lines) AS x(colour text, size text, quantity integer)
    WHERE COALESCE(x.quantity, 0) <= 0 OR nullif(btrim(COALESCE(x.size, '')), '') IS NULL
  ) THEN
    PERFORM public.fn_raise('E_INVALID_DELIVERY_LINE', 'delivery lines need a size and positive quantity');
  END IF;

  v_hash := public.fn_request_hash(jsonb_build_object(
    'p_order', p_order, 'p_lines', p_lines, 'p_date', p_date, 'p_notes', p_notes
  ));
  v_prev := public.fn_replay('rpc_create_delivery_lines', p_key, v_hash);
  IF v_prev IS NOT NULL THEN
    RETURN v_prev;
  END IF;

  SELECT * INTO v_order
  FROM public.production_orders
  WHERE id = p_order
  FOR UPDATE;

  IF NOT FOUND THEN
    PERFORM public.fn_raise('E_NOT_FOUND', 'production order not found');
  END IF;
  IF v_order.status = 'cancelled' THEN
    PERFORM public.fn_raise('E_ORDER_CANCELLED', 'cannot deliver a cancelled order');
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.delivery_lines dl
    JOIN public.deliveries d ON d.id = dl.delivery_id
    WHERE d.order_id = p_order AND dl.legacy_unallocated
  ) THEN
    PERFORM public.fn_raise(
      'E_LEGACY_DELIVERY_ALLOCATION_REQUIRED',
      'historical deliveries need colour/size allocation before new line deliveries'
    );
  END IF;

  WITH raw AS (
    SELECT nullif(btrim(x.colour), '') AS colour,
           nullif(btrim(x.size), '') AS size,
           x.quantity
    FROM jsonb_to_recordset(p_lines) AS x(colour text, size text, quantity integer)
  ),
  input AS (
    SELECT colour, size, sum(quantity)::integer AS quantity
    FROM raw
    GROUP BY colour, size
  )
  SELECT sum(quantity)::integer, jsonb_agg(jsonb_build_object(
    'colour', colour, 'size', size, 'quantity', quantity
  ))
  INTO v_total, v_lines
  FROM input;

  IF EXISTS (
    WITH raw AS (
      SELECT nullif(btrim(x.colour), '') AS colour,
             nullif(btrim(x.size), '') AS size,
             x.quantity
      FROM jsonb_to_recordset(p_lines) AS x(colour text, size text, quantity integer)
    ),
    input AS (
      SELECT colour, size, sum(quantity)::integer AS quantity
      FROM raw GROUP BY colour, size
    )
    SELECT 1
    FROM input i
    WHERE i.quantity > GREATEST(
      COALESCE((
        SELECT sum(wr.accepted)
        FROM public.work_receipts wr
        JOIN public.work_assignments wa ON wa.id = wr.assignment_id
        JOIN public.bundles b ON b.id = wa.bundle_id
        JOIN public.production_order_stages st
          ON st.order_id = b.order_id AND st.stage_code = wa.stage_code
        WHERE b.order_id = p_order
          AND b.status <> 'cancelled'
          AND b.color IS NOT DISTINCT FROM i.colour
          AND b.size IS NOT DISTINCT FROM i.size
          AND st.seq = (
            SELECT max(s2.seq) FROM public.production_order_stages s2
            WHERE s2.order_id = p_order
          )
      ), 0)
      + COALESCE((
        SELECT sum(cr.quantity)
        FROM public.customer_returns cr
        WHERE cr.order_id = p_order AND cr.status = 'active'
          AND cr.disposition = 'stock'
          AND cr.colour IS NOT DISTINCT FROM i.colour
          AND cr.size IS NOT DISTINCT FROM i.size
      ), 0)
      - COALESCE((
        SELECT sum(dl.quantity)
        FROM public.delivery_lines dl
        JOIN public.deliveries d ON d.id = dl.delivery_id
        WHERE d.order_id = p_order AND NOT dl.legacy_unallocated
          AND dl.colour IS NOT DISTINCT FROM i.colour
          AND dl.size IS NOT DISTINCT FROM i.size
      ), 0),
      0
    )
  ) THEN
    PERFORM public.fn_raise('E_DELIVERY_EXCEEDS_READY', 'delivery quantity exceeds accepted available pieces for a colour/size');
  END IF;

  INSERT INTO public.deliveries (code, order_id, quantity, delivery_date, notes, created_by)
  VALUES (
    public.fn_next_code('DLV', 4),
    p_order,
    v_total,
    COALESCE(p_date, current_date),
    nullif(btrim(COALESCE(p_notes, '')), ''),
    auth.uid()
  )
  RETURNING * INTO v_delivery;

  INSERT INTO public.delivery_lines (delivery_id, colour, size, quantity)
  SELECT v_delivery.id, x.colour, x.size, x.quantity
  FROM jsonb_to_recordset(v_lines) AS x(colour text, size text, quantity integer);

  v_result := to_jsonb(v_delivery) || jsonb_build_object(
    'lines',
    COALESCE((
      SELECT jsonb_agg(to_jsonb(dl) ORDER BY dl.colour NULLS FIRST, dl.size)
      FROM public.delivery_lines dl
      WHERE dl.delivery_id = v_delivery.id
    ), '[]'::jsonb)
  );

  PERFORM public.fn_audit('insert', 'deliveries', v_delivery.id::text, NULL, v_result);
  PERFORM public.fn_remember('rpc_create_delivery_lines', p_key, v_hash, v_result);
  RETURN v_result;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Customer return. A return is linked to the exact delivery line and cannot
-- exceed its unreturned quantity. "stock" returns become available for
-- redelivery on this order. "rework" and "scrap" are recorded but do not post
-- to a general finished-goods ledger because that valuation/workflow is not
-- defined in the approved project rules yet.
CREATE OR REPLACE FUNCTION public.rpc_create_customer_return(
  p_order uuid,
  p_delivery uuid,
  p_delivery_line uuid,
  p_quantity integer,
  p_reason text,
  p_disposition text,
  p_date date DEFAULT NULL,
  p_key text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_order public.production_orders;
  v_line public.delivery_lines;
  v_delivery_order uuid;
  v_returned integer;
  v_hash text;
  v_prev jsonb;
  v_return public.customer_returns;
  v_result jsonb;
BEGIN
  PERFORM public.fn_require('production.delivery.create');

  IF nullif(btrim(COALESCE(p_key, '')), '') IS NULL THEN
    PERFORM public.fn_raise('E_IDEMPOTENCY_KEY_REQUIRED', 'return idempotency key is required');
  END IF;
  IF COALESCE(p_quantity, 0) <= 0 THEN
    PERFORM public.fn_raise('E_INVALID_RETURN_QTY', 'return quantity must be greater than zero');
  END IF;
  IF nullif(btrim(COALESCE(p_reason, '')), '') IS NULL THEN
    PERFORM public.fn_raise('E_RETURN_REASON_REQUIRED', 'return reason is required');
  END IF;
  IF p_disposition IS NULL OR p_disposition NOT IN ('rework', 'scrap', 'stock') THEN
    PERFORM public.fn_raise('E_INVALID_RETURN_DISPOSITION', 'invalid return disposition');
  END IF;

  v_hash := public.fn_request_hash(jsonb_build_object(
    'p_order', p_order, 'p_delivery', p_delivery, 'p_delivery_line', p_delivery_line,
    'p_quantity', p_quantity, 'p_reason', p_reason, 'p_disposition', p_disposition,
    'p_date', p_date
  ));
  v_prev := public.fn_replay('rpc_create_customer_return', p_key, v_hash);
  IF v_prev IS NOT NULL THEN
    RETURN v_prev;
  END IF;

  SELECT * INTO v_order
  FROM public.production_orders
  WHERE id = p_order
  FOR UPDATE;

  IF NOT FOUND THEN
    PERFORM public.fn_raise('E_NOT_FOUND', 'production order not found');
  END IF;
  IF v_order.status = 'cancelled' THEN
    PERFORM public.fn_raise('E_ORDER_CANCELLED', 'cannot return against a cancelled order');
  END IF;

  SELECT dl, d.order_id
  INTO v_line, v_delivery_order
  FROM public.delivery_lines dl
  JOIN public.deliveries d ON d.id = dl.delivery_id
  WHERE dl.id = p_delivery_line AND d.id = p_delivery
  FOR UPDATE OF dl;

  IF NOT FOUND OR v_delivery_order <> p_order THEN
    PERFORM public.fn_raise('E_DELIVERY_LINE_NOT_FOUND', 'delivery line does not belong to this order');
  END IF;
  IF v_line.legacy_unallocated THEN
    PERFORM public.fn_raise('E_LEGACY_RETURN_ALLOCATION_REQUIRED', 'historical delivery has no colour/size allocation');
  END IF;

  SELECT COALESCE(sum(cr.quantity), 0)::integer
  INTO v_returned
  FROM public.customer_returns cr
  WHERE cr.delivery_line_id = v_line.id AND cr.status = 'active';

  IF v_returned + p_quantity > v_line.quantity THEN
    PERFORM public.fn_raise('E_RETURN_EXCEEDS_DELIVERED', 'return quantity exceeds the remaining delivered quantity');
  END IF;

  INSERT INTO public.customer_returns (
    code, order_id, delivery_id, delivery_line_id, colour, size, quantity,
    reason, disposition, returned_on, idempotency_key, request_hash, created_by
  )
  VALUES (
    public.fn_next_code('RET', 4), p_order, p_delivery, p_delivery_line,
    v_line.colour, v_line.size, p_quantity, btrim(p_reason), p_disposition,
    COALESCE(p_date, current_date), p_key, v_hash, auth.uid()
  )
  RETURNING * INTO v_return;

  v_result := to_jsonb(v_return);
  PERFORM public.fn_audit('insert', 'customer_returns', v_return.id::text, NULL, v_result);
  PERFORM public.fn_remember('rpc_create_customer_return', p_key, v_hash, v_result);
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_void_customer_return(
  p_return uuid,
  p_reason text,
  p_key text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_return public.customer_returns;
  v_old public.customer_returns;
  v_order_id uuid;
  v_hash text;
  v_prev jsonb;
  v_result jsonb;
BEGIN
  PERFORM public.fn_require('production.delivery.create');

  IF nullif(btrim(COALESCE(p_reason, '')), '') IS NULL THEN
    PERFORM public.fn_raise('E_VOID_REASON_REQUIRED', 'a reason is required to void a return');
  END IF;
  IF nullif(btrim(COALESCE(p_key, '')), '') IS NULL THEN
    PERFORM public.fn_raise('E_IDEMPOTENCY_KEY_REQUIRED', 'void idempotency key is required');
  END IF;

  v_hash := public.fn_request_hash(jsonb_build_object(
    'p_return', p_return, 'p_reason', p_reason
  ));
  v_prev := public.fn_replay('rpc_void_customer_return', p_key, v_hash);
  IF v_prev IS NOT NULL THEN
    RETURN v_prev;
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.customer_returns
  WHERE id = p_return;

  IF NOT FOUND THEN
    PERFORM public.fn_raise('E_NOT_FOUND', 'customer return not found');
  END IF;

  PERFORM 1
  FROM public.production_orders
  WHERE id = v_order_id
  FOR UPDATE;

  SELECT * INTO v_old
  FROM public.customer_returns
  WHERE id = p_return
  FOR UPDATE;

  IF NOT FOUND THEN
    PERFORM public.fn_raise('E_NOT_FOUND', 'customer return not found');
  END IF;
  IF v_old.status = 'void' THEN
    v_result := to_jsonb(v_old);
    PERFORM public.fn_remember('rpc_void_customer_return', p_key, v_hash, v_result);
    RETURN v_result;
  END IF;

  UPDATE public.customer_returns
  SET status = 'void',
      void_reason = btrim(p_reason),
      voided_by = auth.uid(),
      voided_at = now()
  WHERE id = p_return
  RETURNING * INTO v_return;

  v_result := to_jsonb(v_return);
  PERFORM public.fn_audit('update', 'customer_returns', p_return::text,
                          to_jsonb(v_old), v_result);
  PERFORM public.fn_remember('rpc_void_customer_return', p_key, v_hash, v_result);
  RETURN v_result;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Order costing: actual revenue is gross delivered less active returns.
-- Factory-owned material issues are net of returns to stock. Customer-owned
-- materials are excluded. General overhead is allocated monthly by finished
-- accepted pieces; months with no finished pieces remain unallocated rather
-- than being spread equally over an arbitrary order count.
CREATE OR REPLACE FUNCTION public.fn_order_costs(p_from date, p_to date)
RETURNS TABLE(
  order_id uuid,
  code text,
  customer text,
  status text,
  final boolean,
  ordered integer,
  finished integer,
  delivered integer,
  returned integer,
  unit_price numeric,
  materials numeric,
  wages numeric,
  shipping numeric,
  direct_expenses numeric,
  overhead numeric,
  total_cost numeric,
  expected_revenue numeric,
  actual_revenue numeric,
  expected_profit numeric,
  actual_profit numeric,
  cost_per_piece numeric,
  invoiced numeric
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
  PERFORM public.fn_require('account.view');

  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN
    PERFORM public.fn_raise('E_INVALID_PERIOD', 'invalid costing period');
  END IF;

  RETURN QUERY
  WITH base AS (
    SELECT o.id, o.code, o.status, o.quantity, o.unit_price, c.name AS customer_name
    FROM public.production_orders o
    JOIN public.customers c ON c.id = o.customer_id
    WHERE o.status <> 'cancelled'
      AND o.order_date BETWEEN p_from AND p_to
  ),
  fin AS (
    SELECT b.id,
      COALESCE((
        SELECT sum(wr.accepted)
        FROM public.work_receipts wr
        JOIN public.work_assignments wa ON wa.id = wr.assignment_id
        JOIN public.bundles bu ON bu.id = wa.bundle_id
        JOIN public.production_order_stages st
          ON st.order_id = bu.order_id AND st.stage_code = wa.stage_code
        WHERE bu.order_id = b.id
          AND bu.status <> 'cancelled'
          AND st.seq = (
            SELECT max(s.seq) FROM public.production_order_stages s WHERE s.order_id = b.id
          )
      ), 0)::integer AS finished,
      COALESCE((
        SELECT sum(d.quantity) FROM public.deliveries d WHERE d.order_id = b.id
      ), 0)::integer AS delivered,
      COALESCE((
        SELECT sum(cr.quantity) FROM public.customer_returns cr
        WHERE cr.order_id = b.id AND cr.status = 'active'
      ), 0)::integer AS returned
    FROM base b
  ),
  wages AS (
    SELECT bu.order_id, COALESCE(sum(wr.amount), 0) AS total
    FROM public.work_receipts wr
    JOIN public.work_assignments wa ON wa.id = wr.assignment_id
    JOIN public.bundles bu ON bu.id = wa.bundle_id
    GROUP BY bu.order_id
  ),
  mats AS (
    SELECT t.production_order_id AS order_id,
      COALESCE(sum(
        CASE
          WHEN t.direction = 'out' THEN t.quantity * COALESCE(t.unit_cost, 0)
          WHEN t.direction = 'in' THEN -t.quantity * COALESCE(t.unit_cost, 0)
          ELSE 0
        END
      ), 0) AS total
    FROM public.inventory_transactions t
    WHERE t.production_order_id IS NOT NULL
      AND t.ownership = 'factory'
    GROUP BY t.production_order_id
  ),
  direct AS (
    SELECT e.production_order_id AS order_id, COALESCE(sum(e.amount), 0) AS total
    FROM public.expenses e
    WHERE e.production_order_id IS NOT NULL AND e.status = 'active'
    GROUP BY e.production_order_id
  ),
  ship AS (
    SELECT p.production_order_id AS order_id, COALESCE(sum(p.shipping), 0) AS total
    FROM public.purchases p
    WHERE p.production_order_id IS NOT NULL AND p.status = 'active'
    GROUP BY p.production_order_id
  ),
  inv AS (
    SELECT i.order_id,
           COALESCE(sum(i.subtotal - COALESCE(cn.amount, 0)), 0) AS total
    FROM public.invoices i
    LEFT JOIN public.credit_notes cn
      ON cn.invoice_id = i.id AND cn.status = 'active'
    WHERE i.status = 'active' AND i.order_id IS NOT NULL
    GROUP BY i.order_id
  ),
  finished_by_month AS (
    SELECT bu.order_id,
           date_trunc('month', wr.receipt_date)::date AS month_start,
           sum(wr.accepted)::numeric AS finished_qty
    FROM public.work_receipts wr
    JOIN public.work_assignments wa ON wa.id = wr.assignment_id
    JOIN public.bundles bu ON bu.id = wa.bundle_id
    JOIN public.production_order_stages st
      ON st.order_id = bu.order_id AND st.stage_code = wa.stage_code
    WHERE bu.status <> 'cancelled'
      AND wr.accepted > 0
      AND st.seq = (
        SELECT max(s.seq) FROM public.production_order_stages s WHERE s.order_id = bu.order_id
      )
    GROUP BY bu.order_id, date_trunc('month', wr.receipt_date)::date
  ),
  finished_month_totals AS (
    SELECT month_start, sum(finished_qty) AS total_qty
    FROM finished_by_month
    GROUP BY month_start
  ),
  overhead_by_month AS (
    SELECT date_trunc('month', e.expense_date)::date AS month_start,
           sum(e.amount)::numeric AS total
    FROM public.expenses e
    JOIN public.expense_categories ec ON ec.id = e.category_id
    WHERE ec.is_overhead
      AND e.production_order_id IS NULL
      AND e.status = 'active'
    GROUP BY date_trunc('month', e.expense_date)::date
  ),
  allocated_overhead AS (
    SELECT f.order_id,
           sum(o.total * f.finished_qty / nullif(t.total_qty, 0)) AS total
    FROM finished_by_month f
    JOIN finished_month_totals t ON t.month_start = f.month_start
    JOIN overhead_by_month o ON o.month_start = f.month_start
    GROUP BY f.order_id
  ),
  costs AS (
    SELECT b.id,
      COALESCE(m.total, 0)::numeric AS materials,
      COALESCE(w.total, 0)::numeric AS wages,
      COALESCE(s.total, 0)::numeric AS shipping,
      COALESCE(d.total, 0)::numeric AS direct_expenses,
      COALESCE(oh.total, 0)::numeric AS overhead,
      COALESCE(v.total, 0)::numeric AS invoiced
    FROM base b
    LEFT JOIN mats m ON m.order_id = b.id
    LEFT JOIN wages w ON w.order_id = b.id
    LEFT JOIN ship s ON s.order_id = b.id
    LEFT JOIN direct d ON d.order_id = b.id
    LEFT JOIN allocated_overhead oh ON oh.order_id = b.id
    LEFT JOIN inv v ON v.order_id = b.id
  ),
  totals AS (
    SELECT b.*,
      f.finished, f.delivered, f.returned,
      c.materials, c.wages, c.shipping, c.direct_expenses, c.overhead, c.invoiced,
      c.materials + c.wages + c.shipping + c.direct_expenses + c.overhead AS total_cost
    FROM base b
    JOIN fin f ON f.id = b.id
    JOIN costs c ON c.id = b.id
  )
  SELECT
    t.id,
    t.code,
    t.customer_name,
    t.status,
    t.status = 'completed',
    t.quantity,
    t.finished,
    t.delivered,
    t.returned,
    t.unit_price,
    public.fn_money(t.materials),
    public.fn_money(t.wages),
    public.fn_money(t.shipping),
    public.fn_money(t.direct_expenses),
    public.fn_money(t.overhead),
    public.fn_money(t.total_cost),
    public.fn_money(t.quantity * t.unit_price),
    public.fn_money(GREATEST(t.delivered - t.returned, 0) * t.unit_price),
    public.fn_money(t.quantity * t.unit_price - t.total_cost),
    public.fn_money(GREATEST(t.delivered - t.returned, 0) * t.unit_price - t.total_cost),
    CASE WHEN t.finished > 0 THEN round(t.total_cost / t.finished, 2) ELSE NULL END,
    public.fn_money(t.invoiced)
  FROM totals t
  ORDER BY t.code;
END;
$function$;

CREATE OR REPLACE VIEW public.v_ui_costing
WITH (security_invoker = true) AS
SELECT order_id, code, customer, status, final, ordered, finished, delivered,
       returned, unit_price, materials, wages, shipping, direct_expenses, overhead,
       total_cost, expected_revenue, actual_revenue, expected_profit, actual_profit,
       cost_per_piece, invoiced, returned AS returned_qty
FROM public.fn_order_costs('1900-01-01'::date, '2999-12-31'::date);

CREATE OR REPLACE VIEW public.v_ui_order_overhead_allocations
WITH (security_invoker = true) AS
WITH finished_by_month AS (
  SELECT bu.order_id,
         date_trunc('month', wr.receipt_date)::date AS month_start,
         sum(wr.accepted)::numeric AS finished_qty
  FROM public.work_receipts wr
  JOIN public.work_assignments wa ON wa.id = wr.assignment_id
  JOIN public.bundles bu ON bu.id = wa.bundle_id
  JOIN public.production_order_stages st
    ON st.order_id = bu.order_id AND st.stage_code = wa.stage_code
  WHERE bu.status <> 'cancelled'
    AND wr.accepted > 0
    AND st.seq = (
      SELECT max(s.seq) FROM public.production_order_stages s WHERE s.order_id = bu.order_id
    )
  GROUP BY bu.order_id, date_trunc('month', wr.receipt_date)::date
),
finished_month_totals AS (
  SELECT month_start, sum(finished_qty) AS total_qty
  FROM finished_by_month GROUP BY month_start
)
SELECT f.order_id,
       e.id AS expense_id,
       e.code AS expense_code,
       e.expense_date,
       ec.name_ar AS category,
       e.amount AS original_amount,
       f.finished_qty,
       t.total_qty AS month_finished_qty,
       (e.amount * f.finished_qty / nullif(t.total_qty, 0))::numeric AS allocated_amount,
       e.description
FROM finished_by_month f
JOIN finished_month_totals t ON t.month_start = f.month_start
JOIN public.expenses e
  ON date_trunc('month', e.expense_date)::date = f.month_start
JOIN public.expense_categories ec ON ec.id = e.category_id
WHERE ec.is_overhead
  AND e.production_order_id IS NULL
  AND e.status = 'active'
  AND public.has_permission('account.view');

GRANT SELECT ON public.v_ui_order_overhead_allocations TO authenticated;
REVOKE ALL ON public.v_ui_order_overhead_allocations FROM PUBLIC, anon;

CREATE OR REPLACE VIEW public.v_ui_orders
WITH (security_invoker = true) AS
SELECT o.id,
       o.code,
       o.customer_id,
       c.name AS customer_name,
       c.name AS customer,
       o.model,
       o.model AS model_name,
       o.unit_price,
       o.unit_price AS piece_price,
       o.quantity,
       o.order_date,
       o.due_date,
       o.closed_at,
       o.status,
       o.notes,
       o.template_id,
       o.model_image_path,
       COALESCE(dq.delivered, 0) AS delivered_quantity,
       COALESCE(dq.delivered, 0) AS delivered,
       COALESCE(fq.finished, 0) AS finished_quantity,
       COALESCE(cq.cut, 0) AS cut_quantity,
       COALESCE(bq.bundles, 0) AS bundle_count,
       GREATEST(COALESCE(fq.finished, 0) - COALESCE(dq.delivered, 0)
                + COALESCE(sr.stock_returned, 0), 0) AS ready_quantity,
       CASE WHEN o.quantity > 0
            THEN round(COALESCE(cq.cut, 0)::numeric / o.quantity::numeric * 100)::integer
            ELSE 0 END AS cut_percent,
       COALESCE(rq.returned, 0) AS returned_quantity,
       COALESCE(sr.stock_returned, 0) AS stock_returned_quantity
FROM public.production_orders o
JOIN public.customers c ON c.id = o.customer_id
LEFT JOIN LATERAL (
  SELECT sum(d.quantity)::integer AS delivered
  FROM public.deliveries d WHERE d.order_id = o.id
) dq ON true
LEFT JOIN LATERAL (
  SELECT sum(b.quantity)::integer AS cut
  FROM public.bundles b WHERE b.order_id = o.id
) cq ON true
LEFT JOIN LATERAL (
  SELECT count(*)::integer AS bundles
  FROM public.bundles b WHERE b.order_id = o.id
) bq ON true
LEFT JOIN LATERAL (
  SELECT sum(wr.accepted)::integer AS finished
  FROM public.work_receipts wr
  JOIN public.work_assignments wa ON wa.id = wr.assignment_id
  JOIN public.bundles b ON b.id = wa.bundle_id
  JOIN public.production_order_stages s
    ON s.order_id = b.order_id AND s.stage_code = wa.stage_code
  WHERE b.order_id = o.id
    AND b.status <> 'cancelled'
    AND s.seq = (
      SELECT max(s2.seq) FROM public.production_order_stages s2 WHERE s2.order_id = o.id
    )
) fq ON true
LEFT JOIN LATERAL (
  SELECT sum(cr.quantity)::integer AS returned
  FROM public.customer_returns cr
  WHERE cr.order_id = o.id AND cr.status = 'active'
) rq ON true
LEFT JOIN LATERAL (
  SELECT sum(cr.quantity)::integer AS stock_returned
  FROM public.customer_returns cr
  WHERE cr.order_id = o.id AND cr.status = 'active' AND cr.disposition = 'stock'
) sr ON true;

CREATE OR REPLACE VIEW public.v_ui_expenses
WITH (security_invoker = true) AS
SELECT e.id,
       e.code,
       e.category_id,
       ec.name_ar AS category,
       ec.is_overhead,
       e.account_id,
       e.amount,
       e.expense_date,
       e.description,
       e.production_order_id AS order_id,
       e.production_order_id,
       e.machine_id,
       e.status,
       e.created_at,
       ec.is_overhead
FROM public.expenses e
LEFT JOIN public.expense_categories ec ON ec.id = e.category_id;

CREATE OR REPLACE VIEW public.v_order_timeline
WITH (security_invoker = true) AS
SELECT o.id AS order_id,
       o.created_at AS at,
       'created'::text AS kind,
       'اتعمل الأمر ' || o.code AS description,
       NULL::text AS actor
FROM public.production_orders o
UNION ALL
SELECT b.order_id,
       b.created_at,
       'cut'::text,
       'اتقص ' || b.quantity::text || ' قطعة ' || COALESCE(b.color, '') || ' — ' || b.op_code,
       NULL::text
FROM public.bundles b
WHERE b.status <> 'cancelled'
UNION ALL
SELECT b.order_id,
       wr.created_at,
       'stage'::text,
       'مرحلة ' || COALESCE(s.name_ar, wa.stage_code) || ': مقبول '
         || COALESCE(wr.accepted, 0)::text || '، مرفوض ' || COALESCE(wr.rejected, 0)::text,
       e.full_name
FROM public.work_receipts wr
JOIN public.work_assignments wa ON wa.id = wr.assignment_id
JOIN public.bundles b ON b.id = wa.bundle_id
JOIN public.employees e ON e.id = wa.employee_id
LEFT JOIN public.production_order_stages s
  ON s.order_id = b.order_id AND s.stage_code = wa.stage_code
UNION ALL
SELECT d.order_id,
       d.created_at,
       'delivery'::text,
       'اتسلم ' || d.quantity::text || ' قطعة — ' || d.code,
       NULL::text
FROM public.deliveries d
UNION ALL
SELECT cr.order_id,
       cr.created_at,
       'return'::text,
       'مرتجع ' || cr.quantity::text || ' قطعة ' || COALESCE(cr.colour, '') || ' '
         || cr.size || ' — ' || cr.code || ' (' || cr.disposition || ')',
       NULL::text
FROM public.customer_returns cr
WHERE cr.status = 'active';

-- ---------------------------------------------------------------------------
-- The temporary legacy helpers are not browser RPCs. The current UI uses
-- v_ui_workers, v_ui_assignments and v_ui_costing; old broad helpers stay
-- private. The old total-only delivery RPC is disabled in favour of line-aware
-- rpc_create_delivery_lines.
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon, authenticated, service_role;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public
  FROM PUBLIC, anon, authenticated, service_role;

DO $grants$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS signature
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind = 'f'
      AND left(p.proname, 4) = 'rpc_'
      AND p.proname NOT IN (
        'rpc_open_work',
        'rpc_alerts',
        'rpc_customer_supply_stock',
        'rpc_list_workers',
        'rpc_create_delivery'
      )
  LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.signature);
  END LOOP;
END;
$grants$;

GRANT EXECUTE ON FUNCTION public.has_permission(text),
  public.fn_money(numeric),
  public.fn_order_costs(date, date)
TO authenticated;

-- Pin search_path on every public function, not only SECURITY DEFINER ones.
DO $paths$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS signature
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind = 'f'
      AND NOT EXISTS (
        SELECT 1
        FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) cfg
        WHERE cfg LIKE 'search_path=%'
      )
  LOOP
    EXECUTE format('ALTER FUNCTION %s SET search_path = public, pg_temp', r.signature);
  END LOOP;
END;
$paths$;

-- ---------------------------------------------------------------------------
-- Supabase Storage server-side limits. Browser validation is only a UX aid.
DO $storage$
BEGIN
  IF to_regclass('storage.buckets') IS NOT NULL THEN
    UPDATE storage.buckets
    SET file_size_limit = 6291456,
        allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
    WHERE id = 'order-models';
  END IF;

  IF to_regclass('storage.objects') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS order_models_write ON storage.objects';
    EXECUTE $policy$
      CREATE POLICY order_models_write ON storage.objects
      FOR INSERT TO authenticated
      WITH CHECK (
        bucket_id = 'order-models'
        AND (
          public.has_permission('production.order.create')
          OR public.has_permission('production.order.edit')
        )
      )
    $policy$;
  END IF;
END;
$storage$;

-- Only the non-sensitive signal table is broadcast. Clients re-read their own
-- authorised work through rpc_my_work after receiving a signal.
DO $realtime$
DECLARE
  r record;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    FOR r IN
      SELECT schemaname, tablename
      FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime'
        AND NOT (schemaname = 'public' AND tablename = 'floor_signals')
    LOOP
      EXECUTE format('ALTER PUBLICATION supabase_realtime DROP TABLE %I.%I',
                     r.schemaname, r.tablename);
    END LOOP;

    IF to_regclass('public.floor_signals') IS NOT NULL
       AND NOT EXISTS (
         SELECT 1 FROM pg_publication_tables
         WHERE pubname = 'supabase_realtime'
           AND schemaname = 'public' AND tablename = 'floor_signals'
       ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.floor_signals;
    END IF;
  END IF;
END;
$realtime$;

COMMIT;
