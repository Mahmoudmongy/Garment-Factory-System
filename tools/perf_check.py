#!/usr/bin/env python3
"""سقف الأداء — بيمنع إن التطبيق يتخن من غير ما حد ياخد باله.

المبدأ: مفيش تحسين من غير سقف مثبّت. الأرقام تحت اتقاست فعلًا، والسكربت
بيقارنها بالسقف ده في كل بناء.

المقاسات:
  raw    حجم الملف على القرص
  wire   اللي بيتحمّل فعلًا بعد brotli (ده اللي يهم المستخدم على 4G)

اللي **مش** بيقيسه: زمن أول رسم، وزمن شاشة الأوامر بـ1000 أمر، وتسريب
الذاكرة — دي محتاجة متصفح وLighthouse، وبتتقاس يدويًا مش في CI.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / 'dist'

# السقف: (raw KB, wire KB). رُفع سقف app.js الخام إلى 450KB لاستيعاب شاشة
# صرف الأجور المستقلة (36-worker-pay.js). سقف النقل المضغوط لم يتغير وهو
# الأهم للموبايل: الشاشة الجديدة بتضيف ~4KB مضغوطة بس.
#
# رُفع تاني إلى 480KB لشاشة رئيس الصنايعية بثلاث قوائم (متاح للتسليم /
# متاح للاستلام / تم استلامه) ونافذة «استلام واعتماد» اللي بتحسب المقبول
# لوحده. الشاشة القديمة كانت بتسجّل استلام على طول من غير نافذة، فالزيادة
# دي هي الفرق بين «الرئيس بيستلم بالعدد اللي شافه» و«بيستلم الكمية كلها».
# السقف المضغوط زي ما هو — الزيادة الخام نصّها تعليقات عربية.
#
# 2026-11-30: app.js رُفع 1KB خامًا لرسائل أخطاء حماية الدفاتر؛ سقف النقل المضغوط 105KB لم يتغير.
# db.js رُفع من 40 إلى 42KB لفحص معاملات uuid الفاضية قبل ما تروح للسيرفر;
# السقف كان عند حده بالظبط، والفحص ده اللي بيمنع 22P02 من إنه يوصل كعطل غامض.
#
# 2026-12-11: 24-workers.js رُفع من 42 إلى 44KB خامًا لاختيار خزنة مرتبات الشهر
# الظاهر أعلى نافذة الصرف وتنبيه تجاوز المستحق وأسماء حالات الفشل الجزئي؛
# سقف النقل المضغوط 11KB لم يتغير (الفعلي ~10KB)، والملف وحدة مؤجلة تُحمّل
# مع شاشة الصنايعية مش عند أول فتح.
#
# 2026-12-11: 36-worker-pay.js رُفع من 19 إلى 23KB خامًا لنقل زرار الصرف إلى
# مكانه المنطقي على الإيصال المعتمد (مع تعليم افتراضي عليه في نافذة الصرف)،
# وتفاصيل قابلة للضغط من مربعات المؤشرات أعلى الشاشة؛ سقف النقل المضغوط 6KB
# لم يتغير (الفعلي ~5.6KB)، والملف وحدة مؤجلة تُحمّل مع شاشة صرف الأجور.
#
# 2026-12-11: 36-worker-pay.js رُفع إلى (26, 7) لترتيب الحالات الثلاث كما طلب
# المستخدم: «تم اعتماده» أولًا وفيه الصرف، ثم «تم تسليمه»، ثم تاب جديد
# «لسه في إيد الصنايعي» من bundle_queue الحالي، مع قسم رواتب من غير إيصالات
# داخل تاب المعتمد؛ الفعلي ~25.2KB خامًا و~6.4KB مضغوطًا، والملف مؤجل كما هو.
#
# 2026-12-11: 24-workers.js رُفع إلى (56, 13) لقايمة وظائف منطقية في إضافة
# الموظف وتعديله (بدل كتابة حرة، مع «وظيفة تانية» وقيمة قديمة محفوظة)،
# وربط طريقة حساب الأجر عند الإضافة بنفس rpc_set_pay_terms الموجود في
# صفحة الموظف مع اقتراح من الوظيفة قابل للتغيير، وجدول «سجل تعديلات الأجر»
# في صفحة الموظف (كان بكام وبقى بكام والزيادة قد إيه ومين سجّلها)؛
# الفعلي ~54.8KB خامًا و~12.7KB مضغوطًا، والملف وحدة مؤجلة كما هو.
#
# 2026-12-11: 36-worker-pay.js رُفع إلى (36, 9) ثم أُلغي زرار «محاسبة الخميس»
# بناءً على طلب المستخدم واستُبدل بتقسيم الشاشة لتابين حسب نوع الحساب من
# employee_pay_terms (بالقطعة من قالب الإنتاج / راتب ثابت)، وسطر واحد لكل
# صنايعي في «تم اعتماده» بتفاصيل إيصالاته عند الضغط على السطر؛ الفعلي
# ~31.3KB خامًا و~7.4KB مضغوطًا، والملف وحدة مؤجلة تُحمّل مع شاشة الصرف فقط.
#
# 2026-12-11: 24-workers.js رُفع إلى (61, 14) لأن نافذة تعديل الموظف الموجود
# بقت بتعدّل طريقة الأجر الثابت في نفس النافذة (وحقل سعر القطعة اتشال من
# الإضافة والتعديل لأنه بييجي من قالب أمر الإنتاج)؛ الفعلي ~59.4KB خامًا
# و~13.6KB مضغوطًا، والملف وحدة مؤجلة كما هو.
#
# 2026-12-11: 24-workers.js رُفع إلى (65, 15) لاختيار «+ إضافة وظيفة جديدة»
# في الإضافة والتعديل، ونقل الصنعة بعد طريقة حساب الأجر وتفعيلها للقطعة
# (الإنتاج) بس لأن مراحلها من قالب أمر الإنتاج؛ الفعلي ~63.7KB خامًا
# و~14.3KB مضغوطًا، والملف وحدة مؤجلة كما هو.
BUDGETS = {
    'app.js': (481, 105),
    'js/12-cut-orders.js': (16, 5),
    'js/24-workers.js': (65, 15),
    'js/25-accounts.js': (22, 6),
    'js/26-expenses.js': (15, 5),
    'js/30-reports.js': (24, 8),
    'js/34-help.js': (8, 3),
    'js/35-my-work.js': (20, 6),
    'js/36-worker-pay.js': (36, 9),
    'js/40-paging.js': (8, 3),
    'db.js': (42, 13),
    'index.html': (46, 14),
    # Calendar picker styles are shared across all date fields; compressed wire cap stays 2KB.
    'interaction-tables.css': (6, 2),
}

# إجمالي اللي بيتحمّل أول فتح — أهم رقم للمستخدم على موبايل بطيء.
LAZY_ASSETS = {'js/24-workers.js', 'js/25-accounts.js', 'js/26-expenses.js', 'js/35-my-work.js', 'js/36-worker-pay.js'}
TOTAL_WIRE_KB = 135


def kb(n):
    return n / 1024


def brotli_size(path):
    """حجم الملف بعد brotli، وNone لو brotli مش متاح."""
    try:
        import brotli
    except ImportError:
        return None
    return len(brotli.compress(path.read_bytes(), quality=11))


def main():
    if not DIST.exists():
        print('PERF CHECK: dist/ مش موجود — شغّل node tools/build-static.js الأول')
        return 1

    fails = []
    total_wire = 0.0
    lazy_wire = 0.0
    rows = []

    for name, (raw_budget, wire_budget) in BUDGETS.items():
        path = DIST / name
        if not path.exists():
            fails.append(f'{name}: مش موجود في dist/')
            continue

        raw = kb(path.stat().st_size)
        wire_bytes = brotli_size(path)
        wire = kb(wire_bytes) if wire_bytes is not None else None

        if raw > raw_budget:
            fails.append(f'{name}: {raw:.0f}KB خام > السقف {raw_budget}KB')
        if wire is not None:
            if name in LAZY_ASSETS:
                lazy_wire += wire
            else:
                total_wire += wire
            if wire > wire_budget:
                fails.append(f'{name}: {wire:.0f}KB على الشبكة > السقف {wire_budget}KB')
            rows.append(f'  {name:<12} {raw:>6.0f}KB خام  →  {wire:>6.0f}KB على الشبكة'
                        f'  (سقف {wire_budget}KB)')
        else:
            rows.append(f'  {name:<12} {raw:>6.0f}KB خام  (brotli مش متاح — قِس يدويًا)')

    if total_wire > TOTAL_WIRE_KB:
        fails.append(f'إجمالي أول فتح {total_wire:.0f}KB > السقف {TOTAL_WIRE_KB}KB')

    print('PERF CHECK:')
    for r in rows:
        print(r)
    print(f'  إجمالي أول فتح: {total_wire:.0f}KB على الشبكة (سقف {TOTAL_WIRE_KB}KB)')
    print(f'  وحدات مؤجلة عند فتح شاشتها: {lazy_wire:.0f}KB على الشبكة')

    if fails:
        print('\nPERF CHECK: FAIL')
        for f in fails:
            print('  - ' + f)
        return 1

    print('PERF CHECK: OK — كله جوّه السقف')
    return 0


if __name__ == '__main__':
    sys.exit(main())
