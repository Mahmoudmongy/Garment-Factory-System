# OPEN BUSINESS DECISIONS (not decided by the author — defaults noted, nothing invented as final)

| # | Decision | Current default in code |
|---|---|---|
| 1 | How is a customer's operational letter chosen? (initial of the Latin name vs automatic) | Admin may pass a letter; otherwise next free letter A–Z excluding I, L, O (prototype behaviour). Cannot be changed later via RPC. |
| 2 | Are voided/expired operational codes ever reused? | Never reused (code stays reserved). |
| 3 | Allowed `employment_type` values | Free text. |
| 4 | Default permissions of roles other than admin (factory_manager, production_manager, foreman, worker, finishing_worker, accountant, storekeeper, quality, viewer) | Conservative seed in migration 7; foreman/worker/accountant follow the earlier spec; others are minimal. |
| 5 | Can a user hold a role while having the head-worker data scope limited to "their" orders / "own work only" for workers? | Not modelled (row-level scoping comes with the Production modules). |
| 6 | Should reversals be blocked when they would make an account negative? | Yes (same rule as normal postings). |
| 7 | Allow negative stock in any case (e.g. emergency adjustment)? | No. |
| 8 | Inventory valuation method (average / FIFO / last cost) | **Approved in 0115:** last valid purchase cost, not weighted average. Reversed receipts are excluded. Used for stock value and issue cost. |
| 9 | Unit master and unit conversions | `base_unit` is text, no conversions. |
| 10 | Stock reservation for production orders | Not modelled. |
| 11 | Transfers between financial accounts | Not modelled (not in the source-type list). |
| 12 | Customer name uniqueness | Not enforced. |
| 13 | Order-specific leftovers: stay reserved or return to general stock | Not modelled (Materials module). |
| 14 | Can an admin deactivate themselves while other admins exist | Allowed; removing own admin ROLE is blocked. |
| 15 | Opening balance changes after transactions | Blocked; use an adjustment transaction. |
| 16 | Supplier master | Not modelled. |

| 17 | توزيع رواتب العاملين ذوي الأجر الشهري/الأسبوعي/اليومي على أوامر التشغيل | **معتمد ومنفذ في 0114:** توزيع إجمالي الأجر الثابت للشهر على أوامر الشهر بنسبة القطع المنجزة (قطع الأمر / قطع المصنع)، على أساس الاستحقاق لا تاريخ الصرف. |
| 18 | هل مرتجع "المخزن" مخزون تام للمنتج أم كمية متاحة لإعادة التسليم فقط؟ | يسجل ككمية متاحة لإعادة التسليم؛ لا يوجد قيد مخزون تام أو تقييم مالي. |
| 19 | أثر إعادة التشغيل على المراحل والأجور | يسجل كمرتجع بانتظار إعادة المعالجة؛ لا يعاد فتح المراحل ولا تعدل الأجور تلقائيًا. |
| 20 | أثر الإعدام على التكلفة والمخزون والعميل | يسجل سبب الإعدام فقط؛ لا يتم شطب مخزون أو إنشاء مصروف/إشعار دائن تلقائيًا. |
| 21 | تخصيص أذون التسليم التاريخية التي لا تحتوي لونًا ومقاسًا | تظهر كسطور قديمة غير موزعة؛ يمنع النظام مرتجعها أو التسليم اللاحق حتى اعتماد تخصيص يدوي. |
| 22 | نطاق النظام المالي الحالي | **معتمد:** استكمال الدفاتر الفرعية الحالية للعملاء والموردين والخزنة والعاملين فقط؛ لا يُنفذ دفتر أستاذ عام مزدوج القيد الآن. يجب إبقاء التصميم قابلًا للتوسع مستقبلًا إلى General Ledger دون فرض قيود يومية مزدوجة أو تغيير النطاق الحالي. |

| 23 | المصروفات العامة في شهر لا توجد فيه قطع مقبولة بالمرحلة النهائية | تظل غير موزعة في ذلك الشهر؛ لا يتم ترحيلها تلقائيًا إلى شهر لاحق دون اعتماد صاحب المصنع/المحاسب. |

| 24 | الأثر المالي لمرتجعات العميل | **معتمد:** لا خصم عند تسجيل المرتجع. الخصم فقط عند اعتماد القطع كإشعار دائن، وبسعر القطعة الأصلي في إذن التسليم. القطع المرتجعة للإصلاح لا تخصم من حساب العميل ولا تقبل إشعارًا دائنًا ما دامت مصنفة لإعادة التشغيل. |

| 25 | خصم الدفعات اليدوية/السلف من مستحق الفترة في تشغيل الرواتب | **معتمد في 0113:** التشغيل يدفع الأقل بين مستحق الفترة والمستحق الكلي (`fn_worker_due`)؛ لا يُعاد دفع ما سبق صرفه، وفشل موظف لا يُسقط التشغيل كله. توزيع الأجر الثابت على الأوامر ما زال قرارًا مفتوحًا (#17). |

| 26 | تغيير راتب موظف وسط الشهر | **معتمد في 0114:** يُحتسب بالنسب — الشهري بأيام الشهر، الأسبوعي بالأيام/7، واليومي بأيام الحضور. |
| 27 | تعارض عمليتين ماليتين في نفس اللحظة | **معتمد:** واحدة تقف. النظام يستخدم أقفال الصفوف وفحوصًا خادمية؛ عند deadlock تُجهض إحداهما ولا يحدث فساد بيانات. |
| 28 | عرض الحسابات المالية المتوقفة | **مغلق:** لا حاجة لعرضها طالما رصيدها صفر؛ تظل مخفية من تقرير النقدية. |

| 29 | تعدد مخازن المصنع | **معتمد في 0115:** الصرف/المرتجع يوزّعان على كل المخازن النشطة من النوع المطلوب؛ شاشة الرصيد تعرض نفس الكمية القابلة للصرف. |
| 30 | مرتجع شراء جزئي أو مرتجع للمورد | **معتمد في 0116:** `rpc_create_purchase_return` يرجع كمية كل سطر إلى المخزن ويخفض رصيد المورد أو يسجل استردادًا نقديًا، ويمنع تجاوز الكمية القابلة للإرجاع. `rpc_void_purchase_return` يعكس الأثر المخزني والمالي. |
| 31 | تسوية/جرد/رصيد افتتاحي للمخزون | **معتمد في 0117:** `rpc_adjust_stock` يسجل تسوية موجبة/سالبة أو رصيدًا افتتاحيًا (زيادة فقط)، ويرفض النقص الذي يجعل الرصيد سالبًا. `rpc_void_stock_adjustment` يعكس التسوية. |
| 32 | إلغاء تحويل مخزني | **معتمد في 0118:** `rpc_void_stock_transfer` ينشئ حركتي عكس مرتبطتين بالتحويل الأصلي عبر `reverses_id`، ويمنع الإلغاء المزدوج. شاشة الحركة تعرض زر الإلغاء للتحويل الأصلي فقط. |
| 33 | سياسة تقييم المخزون | **معتمد في 0115:** آخر سعر شراء ساري (وليس متوسطًا مرجّحًا)، مع استبعاد استلامات الشراء الملغاة. يُستخدم في قيمة المخزون وفي تكلفة الصرف. |

