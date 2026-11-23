# Reverse engineering — reference Garment Factory system

Source: `https://web-production-e1789.up.railway.app` (Next.js App Router, Supabase/Postgres).
Everything below was **recovered from the shipped client and confirmed against the live API**, not guessed.

## How this was obtained

- Harvested **29** JS bundles (970 KB) across 15 routes.
- Parsed every `from(...).select(...)` call site → table/column inventory.
- Parsed every `f4("rpc_...")` call site → RPC contract.
- Logged in and probed each table/view over PostgREST with the real session token.
- Called `rpc_report` / `rpc_analytics` live to confirm payload shapes and formulas.

## Architecture (differs from ours)

| Aspect | Reference | Notes |
|---|---|---|
| Client | Next.js App Router, client components | not a no-build SPA |
| DB access | `supabase-js` straight from the browser | RLS + `security definer` RPCs |
| Auth | Supabase Auth (GoTrue), password grant | token in `factory.session.v1` + GoTrue session |
| Permissions | `rpc_my_permissions` → flat key list, cached in localStorage | UI gates on `has(key)` |
| Money | integer-free `numeric`, rounded client-side to 2dp | `Math.round(100*x)/100` |
| Writes | always through RPC, always with `p_key` idempotency | no direct inserts in UI |

## Data model — verified columns

Probed live. These are the real column sets.

**`customers`** (12) — `address`, `code`, `created_at`, `created_by`, `id`, `is_active`, `name`, `notes`, `op_letter`, `phone`, `updated_at`, `updated_by`

**`employees`** (17) — `code`, `craft_stages`, `created_at`, `created_by`, `department`, `employment_type`, `full_name`, `id`, `id_document_path`, `job_title`, `notes`, `phone`, `phone2`, `start_date`, `status`, `updated_at`, `updated_by`

**`expense_categories`** (6) — `code`, `created_at`, `id`, `is_active`, `is_overhead`, `name_ar`

**`fabric_movements`** (9) — `created_at`, `created_by`, `customer_id`, `id`, `idempotency_key`, `movement_date`, `movement_type`, `notes`, `request_hash`

**`financial_accounts`** (10) — `account_type`, `allow_negative`, `code`, `created_at`, `created_by`, `id`, `is_active`, `name`, `opening_balance`, `updated_at`

**`inventory_transactions`** (22) — `created_at`, `created_by`, `customer_id`, `direction`, `id`, `idempotency_key`, `item_id`, `notes`, `ownership`, `production_order_id`, `quantity`, `request_hash`, `reverses_id`, `seq`, `source_id`, `source_type`, `transaction_date`, `transfer_group_id`, `txn_type`, `unit`, `unit_cost`, `warehouse_id`

**`items`** (11) — `base_unit`, `category`, `code`, `created_at`, `created_by`, `default_cost`, `id`, `is_active`, `min_quantity`, `name`, `updated_at`

**`machines`** (10) — `code`, `created_at`, `created_by`, `id`, `is_active`, `kind`, `location`, `name`, `notes`, `updated_at`

**`permissions`** (4) — `description_ar`, `is_active`, `key`, `module`

**`profiles`** (8) — `created_at`, `created_by`, `display_name`, `employee_id`, `id`, `is_active`, `updated_at`, `username`

**`reject_reasons`** (5) — `code`, `created_at`, `created_by`, `is_active`, `name_ar`

**`role_permissions`** (2) — `permission_key`, `role_id`

**`roles`** (9) — `code`, `created_at`, `description`, `id`, `is_active`, `is_superuser`, `is_system`, `name_ar`, `updated_at`

**`user_permissions`** (5) — `effect`, `granted_at`, `granted_by`, `permission_key`, `profile_id`

**`user_roles`** (4) — `granted_at`, `granted_by`, `profile_id`, `role_id`

**`v_account_balances`** (6) — `account_id`, `account_type`, `code`, `current_balance`, `name`, `transaction_count`

**`v_audit_log`** (11) — `action`, `employee_id`, `entity_id`, `entity_type`, `id`, `metadata`, `new_values`, `occurred_at`, `old_values`, `reason`, `user_id`

**`v_customer_balances`** (10) — `allocated_total`, `code`, `credit_notes_total`, `customer_id`, `invoiced_total`, `ledger_balance`, `name`, `outstanding_balance`, `payments_total`, `unallocated_advance`

**`v_customer_fabric`** (4) — `color`, `customer_id`, `item_id`, `meters`

**`v_machine_summary`** (9) — `code`, `is_active`, `kind`, `last_maintenance`, `location`, `machine_id`, `maintenance_cost`, `maintenance_count`, `name`

**`v_order_quantities`** (9) — `bundle_count`, `code`, `customer_id`, `cut_qty`, `due_date`, `model`, `order_id`, `ordered_qty`, `status`

**`v_order_stage_progress`** (10) — `accepted`, `cut_qty`, `due_date`, `in_progress`, `name_ar`, `order_id`, `pct`, `rejected`, `seq`, `stage_code`

**`v_supply_stock`** (9) — `base_unit`, `category`, `code`, `item_id`, `last_cost`, `low`, `min_quantity`, `name`, `quantity`

**`v_template_stage_rates`** (3) — `rate`, `stage_code`, `template_id`

**`v_worker_balances`** (6) — `balance`, `code`, `earnings_total`, `employee_id`, `full_name`, `status`

**`workflow_templates`** (6) — `code`, `created_at`, `id`, `is_active`, `is_default`, `name_ar`

Readable but empty at probe time: `expenses`, `financial_transactions`, `purchases`, `customer_payments`, `deliveries`

### RLS-locked from `authenticated`

These exist but deny direct select; access is RPC-only:

- `audit_log`
- `bundle_scans`
- `invoice_lines`
- `invoices`
- `payments`
- `production_orders`
- `quality_checks`
- `settings`
- `transfers`
- `work_assignments`
- `work_receipts`
- `workflow_template_stages`

## RPC contract

Recovered argument names, in call order.

```
rpc_add_expense_category(p_name, p_overhead, p_key)
rpc_alerts()
rpc_analytics(p_from, p_to)
rpc_bundle_lookup(p_code)
rpc_cancel_assignment(p_id, p_reason)
rpc_create_customer(p_payload, p_key)
rpc_create_employee(p_payload, p_key)
rpc_create_financial_account(p_payload, p_key)
rpc_create_machine(p_payload, p_key)
rpc_create_production_order(p, p_key)
rpc_create_workflow_template(p_name, p_copy_from, p_key)
rpc_customer_supply_stock()
rpc_issue_supplies(p_order, p_date, p_lines, p_notes, p_key)
rpc_list_workers()
rpc_open_work(p_status)
rpc_post_manual_transaction(p_account, p_direction, p_amount, p_date, p_description, p_key)
rpc_post_monthly_salaries(p_month)
rpc_purchase_supplies(p_account, p_date, p_lines, p_shipping, p_shipping_description, p_order, p_supplier, p_notes, p_payment, p_key)
rpc_receive_customer_fabric(p_customer, p_date, p_lines, p_notes, p_key)
rpc_receive_customer_supplies(p_customer, p_date, p_lines, p_order, p_notes, p_key)
rpc_record_expense(p_payload, p_key)
rpc_rename_workflow_template(p_template, p_name, p_key)
rpc_report(p_kind, p_from, p_to)
rpc_reverse_financial_transaction(p_id, p_reason, p_key)
rpc_set_item_min(p_item, p_min, p_key)
rpc_set_template_stages(p_template, p_stages, p_key)
rpc_set_user_permission(p_profile, p_effect, p_key, p_reason)
rpc_transfer_funds(p_id, p_reason, p_key)
rpc_update_employee(p_id, p_patch, p_reason)
rpc_void_expense(p_id, p_reason, p_key)
rpc_void_purchase(p_id, p_reason, p_key)
rpc_void_transfer(p_transfer, p_reason, p_key)
```

## Permission keys (47)

```
account.create
account.transaction.create
account.transaction.reverse
account.view
audit.view
customer.create
customer.creditnote.create
customer.creditnote.void
customer.delete
customer.edit
customer.financial.view
customer.invoice.create
customer.invoice.void
customer.payment.allocate
customer.payment.create
customer.payment.void
customer.view
dashboard.view
employee.create
employee.deactivate
employee.document.upload
employee.edit
expense.create
expense.reverse
expense.view
factory.foreman.quick
inventory.issue
inventory.item.manage
inventory.receive
inventory.return
inventory.view
machine.create
machine.view
production.assignment.create
production.fabric.receive
production.order.create
production.order.view
production.receive
reports.view
storage.supabase
system.permission.manage
system.user.manage
worker.financial.view
worker.payment.create
worker.payroll.view
```

## Reports — `rpc_report(p_kind, p_from, p_to)`

Twelve kinds. Column order is the UI column order.

| kind | columns |
|---|---|
| `production_by_worker` | `code`, `name`, `accepted`, `rejected`, `rework`, `amount` |
| `production_by_stage` | `stage`, `accepted`, `rejected`, `rework` |
| `defects` | `stage`, `reason`, `rejected` |
| `defects_by_worker` | `worker_code`, `worker`, `reason`, `rejected` |
| `fabric_usage` | `order_code`, `customer`, `model`, `color`, `meters`, `pieces`, `meters_per_piece`, `customer_returned`, `customer_remaining` |
| `orders` | `code`, `customer`, `model`, `status`, `order_date`, `due_date`, `ordered`, `cut`, `finished`, `delivered`, `returned` |
| `profitability` | `code`, `customer`, `final`, `ordered`, `finished`, `total_cost`, `cost_per_piece`, `revenue`, `profit` |
| `customer_payments` | `date`, `code`, `customer`, `method`, `reference`, `amount` |
| `customer_balances` | `code`, `customer`, `invoiced`, `paid`, `credit_notes`, `unallocated`, `outstanding` |
| `expenses` | `date`, `code`, `category`, `description`, `order`, `customer`, `machine`, `amount` |
| `payroll` | `paid_at`, `code`, `name`, `from`, `to`, `account`, `earnings`, `net_paid` |
| `cash` | `account`, `type`, `opening`, `in`, `out`, `closing` |

### Confirmed profitability formula

Live response for `PO0014` (240 ordered, 200 wages, unit price 130):

```
materials + wages + shipping + direct_expenses + overhead = total_cost
expected_revenue = ordered * unit_price
actual_revenue   = finished * unit_price          -- only when final
expected_profit  = expected_revenue - total_cost
actual_profit    = actual_revenue  - total_cost
cost_per_piece   = total_cost / finished          -- null when finished = 0
final            = order closed                   -- switches expected_* to actual_*
```
Observed: `ordered=240, unit_price=130 → expected_revenue=31200`, `wages=200 → total_cost=200`,
`expected_profit=31000`, `actual_profit=-200`, `cost_per_piece=null`. Matches exactly.

### Confirmed fabric-usage formula

```
meters_per_piece  = meters / pieces          -- 100/72 = 1.389, 100/76 = 1.316
customer_remaining = customer fabric on hand for that item
```

### Period guard (server-enforced)

`rpc_report` and `rpc_analytics` reject spans over ~400 days with `22023 period is limited to about one year`.
Client mirrors the check before calling.

## Payment method rules (`chunks...9568` module)

Recovered verbatim logic:

```
methods(account_type) =
  'bank'  -> ['cheque', 'bank_transfer']
  'other' -> ['cash', 'cheque', 'bank_transfer']
  else    -> ['cash']

pick(account_type, payment) =
  single allowed method -> that method
  payment.method allowed -> payment.method
  'other' -> 'cash'
  else -> ''  (forces a choice)
```
Validation messages, in order: `اختار شيك ولا تحويل بنكي` → `اكتب رقم الشيك` →
`اكتب تاريخ استحقاق الشيك` → `اكتب رقم التحويل`.

Payload built as:

```js
{ method, reference: method === 'cash' ? null : reference || null,
  due_date: method === 'cheque' ? due : null }
```

## Validation rules recovered from forms

| Form | Rule |
|---|---|
| شراء مستلزمات | account required; date required; ≥1 line; per-line name/qty>0/cost≥0; shipping ≥0; shipping description ≥3 chars when shipping>0; grand total >0 |
| استلام مستلزمات من عميل | customer required; date required and ≤ today; ≥1 line; per-line name and qty>0; existing item must have a unit in `[قطعة, كيلو, متر]` |
| صرف مستلزمات | date required; ≥1 line; item required; qty>0; summed qty per item must not exceed on-hand |
| مصروف | category, account, amount, date required |
| عكس حركة | reason ≥3 chars |

Units are a closed set: `قطعة`, `كيلو`, `متر`.

Item categories: `thread خيط`, `button زراير`, `zipper سوست`, `lining بطانة`,
`packaging تغليف`, `spare_part قطع غيار`, `other أخرى`.

Order status labels: `open مفتوح`, `completed مكتمل`, `cancelled ملغي`.
Account types: `cash كاش`, `bank بنك`, `other أخرى`.

## Date-range presets (reports + analytics)

`today`, `yesterday`, `week` (Sunday-start), `lastweek`, `month`, `lastmonth`, `year`,
`custom`. Month presets anchor to the 1st. Week start uses `(getUTCDay()+1)%7` back-steps,

i.e. Saturday→0, so weeks run Sunday–Saturday.

## Routes

`/` dashboard · `/foreman` · `/orders` · `/orders/new` · `/orders/templates` ·
`/warehouse` · `/customers` · `/workers` · `/accounts` · `/expenses` · `/supplies` ·
`/machines` · `/analytics` · `/reports` · `/admin/users` · `/admin/audit` · `/admin/import`

## Gap analysis — reference vs our schema

Compared against `supabase/migrations/*.sql` as of 2026-11-20.

### Tables the reference has and we do not

- **`fabric_movements`** — `created_at`, `created_by`, `customer_id`, `id`, `idempotency_key`, `movement_date`, `movement_type`, `notes`, `request_hash`
- **`reject_reasons`** — `code`, `created_at`, `created_by`, `is_active`, `name_ar`
- **`workflow_templates`** — `code`, `created_at`, `id`, `is_active`, `is_default`, `name_ar`

### Views the reference has and we do not

- **`v_audit_log`** — `action`, `employee_id`, `entity_id`, `entity_type`, `id`, `metadata`, `new_values`, `occurred_at`, `old_values`, `reason`, `user_id`
- **`v_customer_balances`** — `allocated_total`, `code`, `credit_notes_total`, `customer_id`, `invoiced_total`, `ledger_balance`, `name`, `outstanding_balance`, `payments_total`, `unallocated_advance`
- **`v_customer_fabric`** — `color`, `customer_id`, `item_id`, `meters`
- **`v_machine_summary`** — `code`, `is_active`, `kind`, `last_maintenance`, `location`, `machine_id`, `maintenance_cost`, `maintenance_count`, `name`
- **`v_order_quantities`** — `bundle_count`, `code`, `customer_id`, `cut_qty`, `due_date`, `model`, `order_id`, `ordered_qty`, `status`
- **`v_order_stage_progress`** — `accepted`, `cut_qty`, `due_date`, `in_progress`, `name_ar`, `order_id`, `pct`, `rejected`, `seq`, `stage_code`
- **`v_supply_stock`** — `base_unit`, `category`, `code`, `item_id`, `last_cost`, `low`, `min_quantity`, `name`, `quantity`
- **`v_template_stage_rates`** — `rate`, `stage_code`, `template_id`
- **`v_worker_balances`** — `balance`, `code`, `earnings_total`, `employee_id`, `full_name`, `status`

### Column-level drift

`missing` = reference column we lack. `extra` = our column the reference does not have.

| table | missing | we have extra |
|---|---|---|
| `customers` | `address`, `created_by`, `op_letter`, `updated_by` | `operating_letter` |
| `employees` | `craft_stages`, `created_by`, `department`, `employment_type`, `full_name`, `id_document_path`, `notes`, `phone2`, `start_date`, `status`, `updated_by` | `hired_on`, `is_active`, `kind`, `name` |
| `expense_categories` | `is_overhead` | — |
| `financial_accounts` | `account_type`, `allow_negative`, `created_by`, `opening_balance`, `updated_at` | `kind` |
| `inventory_transactions` | `direction`, `request_hash`, `source_id`, `source_type`, `transaction_date`, `transfer_group_id`, `txn_type`, `unit`, `unit_cost` | `movement`, `txn_date` |
| `items` | `created_by`, `default_cost`, `min_quantity`, `updated_at` | — |
| `machines` | `created_by`, `kind`, `location`, `notes`, `updated_at` | `model`, `purchased_on` |
| `permissions` | `description_ar`, `is_active`, `key`, `module` | `code`, `group_ar`, `name_ar`, `sort_order` |
| `profiles` | `created_by` | `is_superuser`, `last_login_at` |
| `role_permissions` | `permission_key`, `role_id` | `perm_code`, `role_key` |
| `roles` | `code`, `description`, `id`, `is_active`, `is_superuser`, `updated_at` | `key` |
| `user_permissions` | `effect`, `granted_at`, `granted_by`, `permission_key` | `granted`, `perm_code` |
| `user_roles` | `granted_at`, `granted_by`, `role_id` | `role_key` |

### Renames — same concept, different name

These are the highest-risk gaps: a migration must rename, not add, or data is stranded.

| reference | ours | meaning |
|---|---|---|
| `customers.op_letter` | `customers.operating_letter` | opening letter / code prefix |
| `employees.full_name` | `employees.name` | worker name |
| `employees.start_date` | `employees.hired_on` | hire date |
| `employees.status` | `employees.is_active` | employment state (text vs bool) |
| `employees.department` | `employees.kind` | department |
| `financial_accounts.account_type` | `financial_accounts.kind` | cash / bank / other |
| `financial_accounts.opening_balance` | *(none)* | opening balance — we lack it entirely |
| `inventory_transactions.txn_type` | `inventory_transactions.movement` | movement kind |
| `inventory_transactions.transaction_date` | `inventory_transactions.txn_date` | date |
| `roles.code` | `roles.key` | role identifier |
| `roles.id` | *(none)* | reference keys roles by uuid, we key by text |
| `permissions.key` | `permissions.code` | permission identifier |
| `permissions.module` | `permissions.group_ar` | grouping |
| `role_permissions.role_id` + `permission_key` | `role_key` + `perm_code` | join shape |
| `user_roles.role_id` | `user_roles.role_key` | join shape |
| `user_permissions.permission_key` + `effect` | `user_permissions.perm_code` + `granted` | allow/deny overrides |
| `machines.kind` + `location` | `machines.model` + `purchased_on` | different fields entirely |

### Behavioural gaps

| area | reference | ours |
|---|---|---|
| Write path | every mutation is an RPC with `p_key` idempotency + `request_hash` | plain inserts in some places |
| Idempotency | `idempotency_key` + `request_hash` stored on the row | partial |
| Reversal | `reverses_id` links the reversing row to the original | we use `void_reason` only |
| Permissions | 47 keys, per-user allow/deny overrides (`user_permissions.effect`) | role-only |
| Reports | 12 server-side report kinds via one `rpc_report` | aggregated in the client |
| Analytics | one `rpc_analytics` call returns totals + stage/worker breakdowns | not implemented |
| Period guard | 400-day cap enforced server-side | not enforced |
| Payment methods | derived from account type, validated before submit | free choice |
| Units | closed set of three | free text |
| Item minimums | `items.min_quantity` + `rpc_set_item_min` + low-stock badge | absent |
| Workflow templates | `workflow_templates` + stages + `rpc_create_workflow_template` | absent |
| Order cost model | materials + wages + shipping + direct_expenses + overhead | not modelled |
