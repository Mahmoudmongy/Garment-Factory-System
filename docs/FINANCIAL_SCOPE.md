# Financial Scope and Accounting Boundaries

## Current product scope

The current application is a **factory operations and sub-ledger management system**. It supports operational records such as customer/supplier balances, invoices, receipts, payments, cash/bank transactions, expenses, worker earnings/payments, purchases, inventory movements, production orders and costing details.

The current schema and RPC contract do **not** implement a complete double-entry general ledger. In particular, the current product does not provide a complete chart of accounts, journal-entry headers and balanced debit/credit lines, posting-period controls, trial balance, income statement, balance sheet, or cash-flow statement. The presence of financial accounts and transactions does not make it a full accounting package.

Until the owner explicitly approves a general-ledger project, the UI and documentation must not describe this product as a replacement for a full accounting system or claim that it produces audited financial statements.

## Costing behavior

The cost policy for general overhead is documented in `docs/REFERENCE_SPEC.md`: **monthly general overhead is allocated to orders by accepted final-stage pieces completed in that month**. The remediation implements that rule as follows:

- The overhead pool contains active expenses whose category has `is_overhead = true` and which are not linked directly to a production order.
- The pool is grouped by the expense date's calendar month.
- The denominator is the total accepted quantity at each order's final production stage, grouped by receipt month across all orders.
- Each order receives its proportional share for the month(s) in which it had accepted final-stage production.
- If a month has no accepted final-stage pieces, that month's overhead remains unallocated; it is not carried forward automatically.
- An expense explicitly linked to an order is treated as a direct order expense and is not also included in the general overhead pool.

Other costing rules:

- Actual operational revenue is calculated from net delivered quantity: active deliveries less active finished-garment returns, multiplied by the order unit price.
- Factory-owned materials, accepted stage wages recorded in work receipts, order-linked purchase shipping and active expenses explicitly linked to the order are included.
- Customer-owned materials are excluded from factory material cost.
- Expected profit is expected revenue less total cost; actual profit is net delivered revenue less total cost.
- Cost per piece uses accepted final-stage quantity as the denominator.
- **Fixed payroll policy (approved 2026-12-25, migration 0114):** monthly/weekly/daily fixed wages are allocated to production orders by the share of finished pieces in the month. Each month's fixed payroll pool (accrued from pay terms, not from payment dates) is distributed as `order finished pieces / factory finished pieces`. The order share is included in `wages`, `total_cost`, expected/actual profit and cost per piece. A month with no finished pieces leaves its fixed pool unallocated, the same rule as general overhead.
- Mid-period pay-term changes are prorated by calendar days for monthly pay, by days/7 for weekly pay, and by attendance days for daily pay (`fn_fixed_pay_accrued`).
- `worker_payment_allocations` allocates payments against worker earnings/receipts; it is not an additional production cost and must not be added a second time.
- Invoice totals remain a separate measure from net delivered revenue. Recording a return never creates a credit note, refund, or receivable adjustment by itself. A receivable reduction occurs only through the explicit return-credit approval flow.

## Customer-return disposition behavior

The return form exposes three explicit dispositions, with different operational and financial effects:

- **Rework — pending reprocessing**: registration does not create a credit note and does not reduce the customer's receivable. The line remains pending and is not redeliverable yet. An authorized user completes rework through `rpc_complete_customer_return_rework`; this changes the line to **Stock** and makes its quantity available for redelivery. This completion step does not invent a new wage, reset a production stage, or create a worker assignment.
- **Stock — available for redelivery**: the uncredited returned quantity increases the available quantity for that exact colour/size. It does not automatically change the customer's balance. An authorized finance user may explicitly approve all or part of it as a credit note; credited pieces are removed from redelivery capacity until that credit note is voided. This prevents the customer receiving both a credit and a replacement for the same piece.
- **Scrap — unusable**: registration atomically creates a credit note for the full scrapped quantity, valued at the frozen unit price on the original delivery. The caller must have both return permission and `customer.creditnote.create`. If the original delivery has no usable frozen unit price, the entire return transaction fails rather than recording an unvalued scrap credit.

Return creation requires a non-empty idempotency key, locks the customer before the order (the financial lock order), then serializes against delivery creation on the parent order. It validates the remaining quantity on the original delivery line. The UI keeps the same key for retries and disables the submit button while the request is in flight. Automatic scrap credit and return creation commit or roll back together.

A stock/rework-completed return can be voided with a reason only if, for each affected colour/size, delivered quantity would not exceed final accepted production plus the remaining uncredited active stock returns for that same variant. An unused return of a different colour/size cannot cover a consumed return. A return with an active linked credit note cannot be voided until that credit note is voided; the return screen provides the credit-note reversal action before the operational return reversal.

Credit amounts are calculated server-side from the approved quantity multiplied by the original delivery's frozen unit price. Partial approvals are supported for stock returns; already credited quantities cannot be credited again. These are operational safeguards, not a substitute for an owner-approved finished-goods valuation.

## Approved financial scope

The owner has approved continuing with the existing subsidiary ledgers only:

- **Customer ledger:** delivery invoices, credit notes, collections, outstanding balances, and source-document traceability.
- **Supplier ledger:** purchase documents, returns, supplier payments, outstanding balances, and source-document traceability. A supplier payment may reference one purchase invoice through `supplier_payments.purchase_id`; the server validates that the invoice belongs to the supplier and that the payment does not exceed its remaining balance after `paid_now` and active linked payments. A payment without `purchase_id` remains an explicitly unallocated on-account payment. Voiding a linked payment reopens that invoice balance because only active payments count.
- **Cash/financial accounts ledger:** receipts, payments, expenses, transfers, and balances reconciled to actual source transactions.
- **Worker ledger:** daily/weekly/monthly wage entitlements as currently supported, advances, payments, and remaining balances per worker.

A full double-entry General Ledger, journal entries, trial balance, income statement, and balance sheet are **out of current scope**. The design should preserve clear source references, stable transaction identities, explicit reversals, and separation between operational documents and financial effects so a future General Ledger can be added without implementing it now or fabricating balancing entries.

## Cash reversal controls

- Reversing a customer receipt is a cash outflow, not a status-only operation. The customer payment must have exactly one original linked cash movement, and the original movement must match its account and amount.
- Before the receipt is voided, the account row is locked and the available balance is checked through fn_assert_funds. If the receipt money has already been spent, the void is rejected atomically; neither the payment status nor the cash ledger changes.
- The generic reversal RPC remains restricted to unlinked manual cash entries. Reversing a manual inflow also checks and locks the account before inserting the outgoing reversal.
- These checks serialize against every other account withdrawal using the shared account-row lock in migration 0033; this prevents a concurrent withdrawal and reversal from jointly overdrawing a non-negative account.
- Implementation is in migration 0099_customer_payment_void_controls.sql, with SQL and concurrency regressions in test 034 and tools/test_concurrent_customer_payment_void.py.

## Linked-document void integrity

- Legacy invoices that have active invoice-linked credit notes cannot be voided alone; the credit note must be explicitly voided first. Delivery-backed invoices are excluded from this guard because their receivable is derived from deliveries, not the invoice header.
- Supplier and worker payment voids require exactly one original cash movement whose direction, account, and amount match the payment row. Missing, duplicate, or mismatched movements stop the void before either ledger is changed.
- Implementation is in migration 0100_subledger_void_source_integrity.sql; regression coverage is in test 035.

## Payroll calculation review — open before changing payout logic

The current code supports four pay bases, but the existing tests do not yet prove the full effective-date history:

- `fn_worker_due` reads only the pay term effective today and calculates monthly/weekly accrual from that term's `effective_from`; a later term can therefore omit earlier accrued periods.
- `fn_period_due` reads the term effective on `p_to` and applies that one rate/basis across the entire requested period. A mid-period rate or basis change is not segmented.
- Weekly accrual currently rounds the number of days in the period to a whole number of weeks; it does not establish a payroll-week calendar or partial-week rule.
- Daily accrual uses recorded attendance, but the expected treatment of term changes during a period and attendance corrections after a payout needs explicit coverage.

These are identified implementation risks, not an approved payroll policy. Do not patch the calculations by guessing. Before changing them, define whether monthly pay is prorated by calendar days or treated as a full month, how weekly periods are anchored and partial weeks handled, and whether a mid-period change is prorated from its effective date or starts on the next payroll period. Existing paid documents must remain immutable; any correction should be represented by a controlled adjustment/reversal rather than silently rewriting past earnings.

## Decisions still required from the owner/accountant

1. **Resolved 2026-12-25 (0114):** fixed monthly/weekly/daily payroll is allocated to orders by finished-piece share per month.
2. **Resolved 2026-12-25 (0114):** mid-period pay-term changes are prorated by days (monthly by calendar days, weekly by days/7, daily by attendance).
3. What should happen to a month's general overhead when no pieces pass the final stage in that month (remain unallocated, carry forward, or another rule)?
4. Does a return disposition of stock represent finished-goods inventory, customer-held stock, or simply quantity available for re-delivery? What valuation basis applies?
5. What production stages, approvals, and wage adjustments are required for rework?
6. How should scrap affect order cost, inventory, customer receivables, and credit notes?
7. **Approved by the owner:** a customer return reduces receivables only after explicit approval as a credit note. A return designated for repair/rework never reduces the customer's balance.
8. How should historical total-only delivery documents be allocated to colour/size before they can be returned or followed by another delivery?

Until these decisions are approved, the application must keep the affected amounts and effects explicit rather than inventing accounting rules.

## Payroll run behavior after 0113

- The monthly run pays `least(period due, fn_worker_due)`. A manual payout recorded without `period_from/period_to`, or an unallocated advance to a piece worker, no longer causes `E_OVERPAY` and no longer aborts the whole run. A worker is never paid twice for the same earnings.
- For piece workers, allocation lines are built against the amount actually paid, capped by each receipt's open amount, so the payment and its allocations agree to the piaster.
- Each employee is processed in a subtransaction. A failure (for example insufficient cash in the paying account) is returned in `failed`/`failures`; successful employees still post. The result also reports `skipped`/`skips` with a reason.
- `rpc_my_pay_summary.remaining_due` uses `fn_worker_due`, so salaried/weekly/daily workers see their real balance instead of zero. `earned_accepted` remains the piece-work earnings figure for compatibility.
- Fixed monthly/weekly/daily payroll is still **not allocated to production orders**; decision 17 in `docs/OPEN_BUSINESS_DECISIONS.md` remains open. Mid-period pay-term changes are still a policy decision (see below).

