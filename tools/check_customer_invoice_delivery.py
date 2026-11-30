#!/usr/bin/env python3
"""Guard the customer invoice UI against reintroducing manual invoice debt."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
UI = (ROOT / "preview/js/23-customer-page.js").read_text(encoding="utf-8")
TEST = (ROOT / "supabase/tests/028_customer_delivery_receivables.test.sql").read_text(encoding="utf-8")
MIGRATION = (ROOT / "supabase/migrations/0095_customer_delivery_receivables.sql").read_text(encoding="utf-8")

checks = {
    "customer UI creates invoices from delivery documents": "rpc_create_delivery_invoice" in UI,
    "customer UI no longer calls the legacy manual invoice RPC": "rpc_create_invoice'" not in UI and 'rpc_create_invoice",' not in UI,
    "customer UI sends delivery IDs": "p_deliveries: picked" in UI,
    "customer UI does not send a manually entered invoice amount": "p_amount:" not in UI[UI.find("const invSave"):UI.find("const paySave")],
    "invoice total is displayed": "إجمالي الفاتورة" in UI,
    "customer advances are displayed as paid": "دفعات العميل" in UI,
    "remaining invoice balance is displayed": "المتبقي" in UI,
    "database test proves invoice does not double the receivable": "issuing the invoice does not double the delivery receivable" in TEST,
    "database test proves prior advances are applied": "the advance is automatically displayed as paid on the invoice" in TEST,
    "database test proves remaining balance after advances": "the invoice displays the remaining amount after the advance" in TEST,
    "server derives invoice amount from actual delivery lines": "sum((dl.quantity - coalesce(billed.quantity, 0)) * d.unit_price)" in MIGRATION,
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(f"{'OK' if passed else 'FAIL'}: {name}")
if failed:
    print("Customer invoice delivery contract failed: " + ", ".join(failed), file=sys.stderr)
    raise SystemExit(1)
print(f"OK: {len(checks)}/{len(checks)} customer invoice delivery checks passed")
