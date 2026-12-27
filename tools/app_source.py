"""مصدر app.js بعد التقسيم.

الواجهة اتقسّمت لموديولات في `preview/js/` مرتبة بالاسم. أغلبها يتلصق في
`/app.js`، بينما الشاشات الثقيلة (العمال، شغلي، صرف الأجور، الخزنة، المصروفات) ووحدات القص والتقارير والمساعدة والترقيم تُقدّم منفصلة. أدوات الفحص الثابت تحتاج
قراءة كل المصدر حتى لو لم يكن كله داخل app.js.

لو أي أداة قرأت `preview/app.js` مباشرة بعد التقسيم هتلاقي ملف مش موجود،
أو تلزق الموديولات بترتيب مختلف عن اللي السيرفر بيلزقها بيه.
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_DIR = ROOT / "preview" / "js"


def app_js_files():
    """كل وحدات الواجهة بترتيب تحميلها، بما فيها وحدة التقارير المنفصلة."""
    return sorted(APP_DIR.glob("*.js"), key=lambda p: p.name)


def app_js_text() -> str:
    """كل مصدر الواجهة لاستخدام فحوص الشاشات والصلاحيات والحقول."""
    return "".join(p.read_text(encoding="utf-8") for p in app_js_files())


def app_bundle_text() -> str:
    """النص الفعلي داخل app.js بعد استبعاد الوحدات المستقلة."""
    return "".join(
        p.read_text(encoding="utf-8")
        for p in app_js_files()
        if p.name not in {"12-cut-orders.js", "24-workers.js", "25-accounts.js", "26-expenses.js", "27-supplies.js", "30-reports.js", "33-audit.js", "34-help.js", "35-my-work.js", "36-worker-pay.js", "37-settings.js", "40-paging.js"}
    )
