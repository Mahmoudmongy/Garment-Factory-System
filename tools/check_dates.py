#!/usr/bin/env python3
"""يتأكد إن كل التواريخ في الواجهة بنسق dd/mm/yyyy.

<input type="date"> بيرسم الشكل بلغة جهاز المستخدم، فبيطلع شهر/يوم/سنة على
أجهزة en-US — اللي بيكتب 05/03 بيتسجل 3 مايو. الفحص ده بيمنع رجوعه.
"""
import re
import sys
from pathlib import Path
from app_source import app_js_text

fails = []

src = app_js_text()

# 1. مفيش <input type="date"> ولا type: 'date' في formDialog.
for i, line in enumerate(src.splitlines(), 1):
    if line.lstrip().startswith(('/*', '*', '//')):
        continue
    if re.search(r'type="date"', line):
        fails.append(f'app.js:{i}: <input type="date"> رجع — استخدم date-in')
    if re.search(r"type:\s*'date'", line):
        fails.append(f"app.js:{i}: type: 'date' رجع — استخدم type: 'dmy'")

# 2. كل حقل تاريخ لازم يكون عليه الصنف date-in عشان ياخد نفس التنسيق.
FIELD_IDS = [
    'oDue', 'spDate', 'invDate', 'payDate', 'cnDate', 'emStart', 'tDate',
    'xfFrom', 'xfTo', 'xeDate', 'rcDate', 'pbDate', 'mtDate',
    'workerStatementFrom', 'workerStatementTo', 'myWorkFrom', 'myWorkTo',
    'ordersFrom', 'ordersTo', 'cutFrom', 'cutTo', 'whFrom', 'whTo',
    'customerDateFrom', 'customerDateTo', 'cashFrom', 'cashTo',
    'eFrom', 'eTo', 'trashFrom', 'trashTo', 'workerPayFrom', 'workerPayTo',
    'purchaseFrom', 'purchaseTo', 'mtFrom', 'mtTo',
    'anFrom', 'anTo', 'repFrom', 'repTo', 'aFrom', 'aTo', 'pbFrom', 'pwDate',
    'ordersFrom', 'ordersTo', 'purchaseFrom', 'purchaseTo', 'customerDateFrom', 'customerDateTo',
    'cutFrom', 'cutTo', 'cashFrom', 'cashTo', 'whFrom', 'whTo', 'mtFrom', 'mtTo',
    'workerPayFrom', 'workerPayTo', 'eFrom', 'eTo', 'trashFrom', 'trashTo',
]
for fid in FIELD_IDS:
    m = re.search(r'<input[^>]*\bid="' + re.escape(fid) + r'"[^>]*>', src)
    if not m:
        fails.append(f'app.js: حقل {fid} مش موجود')
        continue
    if 'date-in' not in m.group(0):
        fails.append(f'app.js: حقل {fid} مفيهوش الصنف date-in')
    if 'inputmode="numeric"' not in m.group(0):
        fails.append(f'app.js: حقل {fid} مفيهوش inputmode="numeric"')

# 2ب. عدّاد مستقل عن القائمة: كل حقل تاريخ لازم يكون date-in، مهما كان اسمه.
# القائمة الثابتة فوق بتنسى أي حقل جديد، فالعدّاد ده بيمسك اللي يضيع.
DATE_FIELDS = re.findall(r'<input[^>]*placeholder="dd/mm/yyyy"[^>]*>', src)
DYNAMIC = 2  # formDialog (id ديناميكي) + data-due (لكل مرحلة)
if len(DATE_FIELDS) != len(FIELD_IDS) + DYNAMIC:
    fails.append(f'app.js: عدد حقول التاريخ {len(DATE_FIELDS)} مش '
                 f'{len(FIELD_IDS) + DYNAMIC} — حدّث FIELD_IDS')
for m in DATE_FIELDS:
    if 'date-in' not in m:
        fails.append(f'app.js: حقل تاريخ مفيهوش date-in: {m[:60]}')

# 3. مفيش قراءة مباشرة .value من حقل تاريخ — لازم تعدي على dateVal/parseDmy.
READ_SITE_IDS = ['oDue', 'spDate', 'invDate', 'payDate', 'cnDate', 'tDate',
                 'xeDate', 'rcDate', 'pbDate', 'mtDate', 'pbFrom']
for fid in READ_SITE_IDS:
    if re.search(r"#\(" + re.escape(fid) + r"'\)\.value", src):
        fails.append(f'app.js: {fid} بيتقرا .value مباشرة — استخدم dateVal')

# 4. دوال التحويل موجودة.
for fn in ('parseDmy', 'formatDmy', 'dateVal', 'dateAr'):
    if not re.search(rf'const {fn} =', src):
        fails.append(f'app.js: الدالة {fn} مش موجودة')

if fails:
    print('FAIL')
    for f in fails:
        print(' -', f)
    sys.exit(1)

print(f'OK  {len(FIELD_IDS)} حقل تاريخ كلهم dd/mm/yyyy، ومفيش type="date"')
