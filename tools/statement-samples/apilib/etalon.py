# -*- coding: utf-8 -*-
"""Еталон очікуваного конверта `СМП_ТестЭталон<Банк><Ид>` для запису відповідей API. JSON, UTF-8, версія 1 (2 — коли запис, до якого еталон, у форматі v2).

Рахується ТІЛЬКИ Python-оракулом (`expected.run`, `oracle_old.run`) з того самого запису, що лежить у макеті
`СМП_ТестОтвет<Банк><Ид>`. Руками й BSL-кодом не рахується.

Формат (поля — російською, як у конверті D28; рядки дат — `ГГГГ-ММ-ДДTгг:хх:сс`, суми — рядки з двома знаками):

```
{ "format": "smp-api-etalon", "formatVersion": 1,
  "bank": "privat" | "mono-fop" | "mono-corp" | "pumb", "id": "Синт…", "synthetic": true,
  "title": "...", "reviewFocus": [1, 2],
  "recording": {"макет": "СМП_ТестОтвет…", "обменов": N},
  "parameters": {"НомерСчета": "...", "НачалоПериода": "...", "КонецПериода": "..."},
  "dependsOn": ["...", ...],                       // від чого залежить еталон (див. нижче)
  "expected": {                                    // режим «очікуване»: що мусить покласти в конверт конектор
     "ЧтениеПолное": true, "ГраницаДоверия": "…", "КлассОтказа": "" | "Повторить" | "ДействиеЧеловека",
     "Операции": [ {колонки конверта D28 без СырыеДанные}, … ],
     "Диагностика": [ {"Уровень","ПорядковыйНомер","Суть","Отступ","Факты":{…}}, … ],
     "ЧужиеСчета": [ {"НомерСчета","НомераСтрок":[…]} ],
     "ОтклоненыПлатформой": [N, …],                 // номери операцій з "Операции", які платформа відкине на межі (правила — `platform_rejected`)
     "Запросы": [ {"Метод","Хост","Путь","Запрос":[[ім'я,значення],…]} ],   // у порядку обмінів запису
     "Паузы": [ {"ПослеЗапроса": k, "Секунд": s, "Причина": "…"} ],
     "ОтступыПрименены": ["dev2", …] },
  "oldProcessing": {                               // режим «стара обробка»: лише поля ключа D17
     "Параметры": {...}, "ПоляКлюча": [ {"ПорядковыйНомер","ДатаДокумента","НомерДокумента","КонтрагентНомерСчета","Сумма"} ],
     "Исключение": null | {"kind","text"}, "Полная": …,
     "ПропущеноБезСледа": [ {"Причина","Ид","ПорядковыйНомер"} ], "Допущения": ["PB-REGL", …] } }
```

* **`Диагностика.Суть`** — стабільний код, а не текст: тест не прив'язується до формулювання, яке ще не визначено.
  Коди: `nonfinal`, `cancelled` (Предупреждение); `reversal-state-change`, `unknown-state`, `unknown-direction`,
  `bad-identifier`, `no-iban` (лише ПУМБ), `bad-amount`, `bad-date`, `unknown-currency`, `conflicting-duplicate` (Ошибка); `account-not-found`, `read-failed`, `work-balance` —
  збій читання з непорожнім класом (Предупреждение: неповне читання, курсор утримується); лише ПУМБ: `foreign-account` (Предупреждение, один на читання з `Количество`: документи, чий рахунок сторін не збігся ні з IBAN, ні з номером запитаного рахунку, -- не операції), `direction-mismatch` (Ошибка рядка: `direction` не збігся з боком за запитаним рахунком), `day-at-threshold` (збій читання, «дія людини»: доба з відповіддю на порозі), `unknown-doc-type` (збій читання, «дія людини»: тип документа поза білим списком руху й переліком відомих «не рух»; `Значение` -- тип, `Документов`, `Сутки` -- перша доба; операцій відповіді немає). Відомі «не рух» (STM, CUR, CUR_C, CUR_S) рядка діагностики не мають.
  `Факты` — те, що текст для людини мусить назвати (банк, статус, опис банку) і чого в ньому не мусить бути (токена).
* **`dependsOn`** — що з зафіксованого ще не виміряно й може змінити еталон: `ИдентификаторПриват` (вибір D36 п. 6), `РеверсСлучай` (випадок
  а/б D36 п. 5 — вимір задачі 1), `ПаузаПослеClientInfo` (D36 п. 9), `РазмерСтраницыMono` (ФОП: «коротша за 500 — остання» — гіпотеза документації; юросіб — ліміт з виміру, не залежність), `ФильтрВалютыПриват` (відступ 1 для валюти), `ТлумачениеГраницы` (як тлумачити день без рядка балансу; береться раніша межа); лише ПУМБ: `ПорогОтветаПУМБ` (поріг відповіді без пагінації для ділення періоду навпіл -- гіпотеза до run2, `C.PUMB_RESPONSE_THRESHOLD`).
* **`ЧужиеСчета`** — як у еталоні зразків: операції, чий власний рахунок не збігається з `Параметры.НомерСчета`;
  рівень діагностики для них пише точка читання (D30), конектор лише віддає операцію.
* **`ОтклоненыПлатформой`** — номери операцій з `Операции`, які порушують правила межі платформи (`СМП_ВыпискаБанка.ПроверитьВыписку`: пуста дата,
  сума не більша за нуль (крім нерозібраної, чий рядок має ідентифікатор операції), напрямок не з контракту, валюта не з трьох цифр, порожній номер рахунку, задовгі номер рахунку контрагента й ідентифікатор): точка читання
  їх відкидає з рядком «Ошибка», тож у конверті результату їх немає. Набір задає оракул (`platform_rejected`, незалежна від BSL реалізація правил), а не вихід
  продукту: тест стверджує, що продукт відкинув рівно ці номери, і лише потім відфільтровує очікувані операції. Еталон без поля (старі знеособлені набори) — порожній набір;
  `sets.build` перевіряє, що для таких еталонів оракул і справді нічого не відкидає.
* `Операции[].НеразобраннаяСумма` — лише в операції, чию суму банк передав, а розібрати її не вдалося: текст банку (`Сумма` тоді `0.00`); в інших операцій поля немає.
* `Запросы` — КОПІЯ запитів запису (метод, хост, шлях, пари запиту), а не обчислення з параметрів: для синтетики це
  самоперевірка генератора (`expected.verify_requests`), для справжніх записів — те, що зробив рекордер.
* `ПорядковыйНомер` — номер запису в порядку читання, з одиниці, усі записи всіх сторінок (зокрема пропущені).
* `СырыеДанные` колонки конверта в еталоні немає: це вихідний запис операції, він порівнюється окремо (тест перевіряє
  лише, що не порожній).
"""
import json

from . import common as C, expected as E, oracle_old as O

FORMAT = 'smp-api-etalon'
VERSION = 1


MAX_COUNTERPARTY_ACCOUNT = 34      # довжина нормалізованого номера рахунку контрагента (реквізит БанковскиеСчета.НомерСчета)
MAX_OPERATION_ID = 50              # довжина ідентифікатора операції


def platform_violations(op):
    """Правила межі платформи для рядка `Операции` еталона -> перелік коротких кодів порушень (порожній — рядок валідний).
    Незалежна реалізація: не читає BSL; збіг із продуктом доводить тест, що порівнює набір відкинутих продуктом із цим."""
    import re
    out = []
    if not op.get('ДатаОперации') or str(op['ДатаОперации']).startswith('0001'):
        out.append('date')
    if float(op['Сумма']) <= 0 and not (op.get('НеразобраннаяСумма') and (op.get('ИдентификаторОперации') or '').strip()):
        out.append('amount')
    if op.get('Направление') not in ('Поступило', 'Списано'):
        out.append('direction')
    ccy = op.get('Валюта') or ''
    if ccy and not re.fullmatch(r'[0-9]{3}', ccy):
        out.append('currency')
    if not op.get('НомерСчета'):
        out.append('account')
    if len(re.sub(r'\s', '', op.get('КонтрагентНомерСчета') or '')) > MAX_COUNTERPARTY_ACCOUNT:
        out.append('counterparty-account')
    if len(op.get('ИдентификаторОперации') or '') > MAX_OPERATION_ID:
        out.append('identifier')
    return out


def platform_rejected(ops):
    """Номери рядків `Операции`, які платформа відкине на межі (див. `platform_violations`)."""
    return sorted(o['ПорядковыйНомер'] for o in ops if platform_violations(o))


def _old_section(rec, p):
    res = O.run(rec, p)
    sec = {'Параметры': {'НомерСчетаУстаревший': p.old_account_obsolete,
                         'ВалютаСчета': p.old_account_currency, 'ПоясСеанса': p.old_session_tz},
           'ПоляКлюча': _key(res),
           'Исключение': res.error, 'Полная': res.complete,
           'ПропущеноБезСледа': [{'Причина': a, 'Ид': b, 'ПорядковыйНомер': c} for a, b, c in res.dropped],
           'Допущения': sorted(res.used)}
    return sec, res


def _key(res):
    return [{'ПорядковыйНомер': r.n, 'ДатаДокумента': C.iso(r.fields['ДатаДокумента']), 'НомерДокумента': r.fields['НомерДокумента'],
             'КонтрагентНомерСчета': r.fields['КонтрагентНомерСчета'], 'Сумма': C.amount_str(r.fields['Сумма'])} for r in res.rows]


def build(scn, disabled=frozenset()):
    """Еталон синтетичного запису."""
    return build_from(scn.recording(), scn.params, sid=scn.sid, title=scn.title, focus=scn.focus, macro=scn.name,
                      synthetic=True, disabled=disabled)


def build_from(rec, p, *, sid, title, focus, macro, synthetic, disabled=frozenset()):
    """Еталон запису (синтетичного чи знеособленого справжнього): тільки оракул, руками й BSL не рахується."""
    exp = E.run(rec, p, disabled)
    old, old_res = _old_section(rec, p)
    if exp.out_of_period:
        # операції поза періодом (в межах запиту) конектор відкидає мовчки (D36 п. 11); попередник їх завантажив би
        old['ПоляКлюча'] = [k for k in old['ПоляКлюча'] if k['ПорядковыйНомер'] not in set(exp.out_of_period)]
    if 'rule_response_out_of_bounds' in exp.rules:
        # аномальна сторінка (відповідь поза межами запиту) в конверт не береться; попередник (без перевірки меж) завантажив би її --
        # ухвалений відступ задачі 4, тож ключі її записів у «старій обробці» не порівнюються
        old['ПоляКлюча'] = [k for k in old['ПоляКлюча'] if k['ПорядковыйНомер'] <= exp.items]
    depends = set()
    if rec.bank == 'privat' and (exp.ops or any(d['Суть'] == 'reversal-state-change' for d in exp.diags)):
        depends.add('ИдентификаторПриват')           # тимчасово `ID` до run2 (D36 п. 6)
    if any(d['Суть'] == 'reversal-state-change' for d in exp.diags) or 'dev4' in exp.applied:
        depends.add('РеверсСлучай')
    if any(x['Причина'] == 'after-client-info' for x in exp.pauses):
        depends.add('ПаузаПослеClientInfo')
    if rec.bank == 'mono-fop' and any(_page_len(e) >= C.fop_page_limit(p) for e in C.statement_exchanges(rec)):
        depends.add('РазмерСтраницыMono')            # ФОП: «коротша за 500 -- остання» -- гіпотеза документації
    if exp.bank_boundary is not None and exp.bank_boundary < p.period_end:
        depends.add('ТлумачениеГраницы')
    if rec.bank == 'privat' and any(o['Валюта'] not in ('980', '') for o in exp.ops):
        depends.add('ФильтрВалютыПриват')
    if rec.bank == 'pumb':
        depends |= {'ИдентификаторПУМБ', 'ВозвратПУМБ', 'ФорматДатыПУМБ', 'ПорогОтветаПУМБ'}   # id/docId, повернення, dd.MM.yyyy HH:mm:ss -- гіпотези до виміру (задача 1)
    d = {'format': FORMAT, 'formatVersion': max(VERSION, rec.manifest['formatVersion']), 'bank': rec.bank, 'id': sid, 'synthetic': synthetic, 'title': title,
         'reviewFocus': focus, 'recording': {'макет': macro, 'обменов': len(rec.exchanges)},
         'parameters': p.to_json(), 'dependsOn': sorted(depends),
         'expected': {'ЧтениеПолное': exp.complete, 'ГраницаДоверия': C.iso(exp.trust), 'КлассОтказа': exp.failure_class,
                      'Операции': exp.ops, 'Диагностика': exp.diags,
                      'ЧужиеСчета': [{'НомерСчета': a, 'НомераСтрок': ns} for a, ns in exp.foreign.items()],
                      'ОтклоненыПлатформой': platform_rejected(exp.ops),
                      'Запросы': exp.requests, 'Паузы': exp.pauses, 'ОтступыПрименены': sorted(exp.applied)},
         'oldProcessing': old}
    return d, exp, old_res


def _page_len(ex):
    from . import recording as R
    try:
        js = R.body_json(ex)
    except R.NotJson:
        return 0
    return len(js) if isinstance(js, list) else 0




def dumps(d):
    """JSON з відступами; елементи великих списків (операції, ключі, запити, паузи, діагностика) — по одному на рядок,
    щоб еталон на 500 операцій лишався читабельним і не роздувався."""
    return _fmt(d, 0) + '\n'


def _fmt(v, level):
    pad = ' ' * (level + 1)
    if isinstance(v, dict):
        if not v:
            return '{}'
        body = ',\n'.join('%s%s: %s' % (pad, json.dumps(k, ensure_ascii=False), _fmt(x, level + 1)) for k, x in v.items())
        return '{\n' + body + '\n' + ' ' * level + '}'
    if isinstance(v, list):
        if not v:
            return '[]'
        if all(isinstance(x, (dict, list)) for x in v):
            body = ',\n'.join(pad + json.dumps(x, ensure_ascii=False, separators=(',', ':')) for x in v)
            return '[\n' + body + '\n' + ' ' * level + ']'
        return json.dumps(v, ensure_ascii=False)
    return json.dumps(v, ensure_ascii=False)
