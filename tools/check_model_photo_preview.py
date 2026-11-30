#!/usr/bin/env python3
"""Static contract for the model-photo lightbox in both order screens."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
CORE = (ROOT / "preview/js/00-core.js").read_text(encoding="utf-8")
NEW_ORDER = (ROOT / "preview/js/10-orders-list.js").read_text(encoding="utf-8")
ORDER_DETAIL = (ROOT / "preview/js/11-order-detail.js").read_text(encoding="utf-8")
CSS = (ROOT / "preview/interaction-tables.css").read_text(encoding="utf-8")

checks = {
    "shared lightbox function": "function openPhotoPreview(src, alt, trigger)" in CORE,
    "delegated image trigger": "closest('[data-photo-preview]')" in CORE,
    "Escape closes the lightbox": "event.key !== 'Escape'" in CORE and "close();" in CORE,
    "outside click closes the lightbox": "event.target === mask" in CORE,
    "explicit close button": "photo-preview-close" in CORE and "closeButton.addEventListener('click', close)" in CORE,
    "new-order local preview is clickable": 'id="oModelPhotoPreview"' in NEW_ORDER and "data-photo-preview" in NEW_ORDER,
    "order-detail signed image is clickable": "model-photo-trigger" in ORDER_DETAIL and "data-photo-preview" in ORDER_DETAIL,
    "order-detail stores the image path for re-signing": "data-photo-path=" in ORDER_DETAIL,
    "signed image URL is refreshed on click": "await OB.signedOrderImageUrl(path)" in CORE and "image.src = freshUrl" in CORE,
    "thumbnail sizing is defined": ".model-photo-thumb" in CSS and "width:112px;height:112px" in CSS,
    "centered responsive overlay is defined": ".photo-preview-mask" in CSS and "place-items:center" in CSS,
    "large image is constrained to viewport": ".photo-preview-image" in CSS and "max-height:88vh" in CSS,
}

failed = [name for name, passed in checks.items() if not passed]
for name, passed in checks.items():
    print(f"{'OK' if passed else 'FAIL'}: {name}")
if failed:
    print("Model photo preview contract failed: " + ", ".join(failed), file=sys.stderr)
    raise SystemExit(1)
print(f"OK: {len(checks)}/{len(checks)} model photo preview checks passed")
