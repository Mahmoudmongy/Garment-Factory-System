"""مصدر app.js بعد التقسيم.

الواجهة اتقسّمت لموديولات في `preview/js/` مرتبة بالاسم، والسيرفر بيلزقها
ملف واحد وقت الطلب. المتصفح والحقول لسه بيشوفوا `/app.js` واحد، فوقت
الفحص لازم يشوف نفس النص ده — مش جزء منه.

لو أي أداة قرأت `preview/app.js` مباشرة بعد التقسيم هتلاقي ملف مش موجود،
أو تلزق الموديولات بترتيب مختلف عن اللي السيرفر بيلزقها بيه.
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_DIR = ROOT / "preview" / "js"


def app_js_files():
    """الموديولات بترتيب التحميل — السيرفر بيلزقها بنفس الترتيب ده."""
    return sorted(APP_DIR.glob("*.js"), key=lambda p: p.name)


def app_js_text() -> str:
    """نفس النص اللي المتصفح بياخده من `/app.js`."""
    return "".join(p.read_text(encoding="utf-8") for p in app_js_files())
