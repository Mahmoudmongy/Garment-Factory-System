# Financial Scope and Accounting Boundaries

## Current product scope

The current application is a **factory operations and sub-ledger management system**. It supports operational records such as customer/supplier balances, invoices, receipts, payments, cash/bank transactions, expenses, worker earnings/payments, purchases, inventory movements, production orders and costing details.

The current schema and RPC contract do **not** implement a complete double-entry general ledger. In particular, the current product does not provide a complete chart of accounts, journal-entry headers and balanced debit/credit lines, posting-period controls, trial balance, income statement, balance sheet, or cash-flow statement. The presence of financial accounts and transactions does not make it a full accounting package.

Until the owner explicitly approves a general-ledger project, the UI and documentation must not describe this product as a replacement for a full accounting system or claim that it produces audited financial statements.

## Costing behavior after the acceptance remediation

- Actual revenue is calculated from net delivered quantity: active deliveries less active finished-garment returns, multiplied by the order unit price.
- Factory-owned materials, accepted stage wages, purchase shipping and expenses explicitly linked to the order remain direct-cost components.
- Customer-owned materials are excluded from factory material purchase cost.
- General overhead is **not allocated to individual orders**. The per-order overhead value and expected/actual profit values are intentionally left unavailable (NULL) until the owner/accountant approves a documented allocation basis.
- The UI labels direct cost as direct cost and does not show a final net profit while overhead allocation is undecided.
- Invoice totals remain a separate measure from net delivered revenue; a return does not automatically create a credit note, refund, or receivable adjustment.

## Customer-return disposition behavior

- **Stock**: the returned quantity is recorded against the original delivery line and becomes available for a later delivery. It is not posted to the supplies inventory ledger because that ledger has no finished-garment SKU/valuation model.
- **Rework**: recorded as pending rework. It does not automatically reset production stages, create new worker assignments, or change worker wages.
- **Scrap**: recorded as scrap. It does not automatically post a write-off, expense, credit note, or customer refund.
- A return can be voided with a reason only if doing so would not make total delivered quantity exceed final accepted production plus the remaining active stock returns.
- These are explicit operational safeguards, not a substitute for an owner-approved inventory valuation or accounting policy.

## Decisions required from the owner/accountant

1. Should the product remain a factory-management/sub-ledger system, or must it become a full double-entry accounting system?
2. What basis should allocate factory overhead (machine hours, labour hours, produced units, direct cost, or another documented basis)?
3. Does a return disposition of stock represent finished-goods inventory, customer-held stock, or simply quantity available for re-delivery? What valuation basis applies?
4. What production stages, approvals, and wage adjustments are required for rework?
5. How should scrap affect order cost, inventory, customer receivables, and credit notes?
6. Should a customer return automatically create a credit note or only after a separate financial approval?
7. How should historical total-only delivery documents be allocated to colour/size before they can be returned or followed by another delivery?

Until these decisions are approved, the application must keep the affected amounts and effects explicit rather than inventing accounting rules.
