# -*- coding: utf-8 -*-
"""Оракул, лінія «за розкладкою»: читання кожного формату за номерами колонок (позицій) файлу.

Це НЕ запуск 1С: розкладки `lay_*` відтворюють порядок колонок читачів продукту (`epf/src` — первинне джерело
порядку колонок), а виходом є одне поняття — «очікуване»: правильне прочитане значення. Правильне значення
визначає сам файл; незалежна лінія «за назвою» (`named.py`) знаходить поле за назвою колонки, а `compare`
звіряє дві лінії. Прийняті припущення про платформу (не перевірені тут) — у PLATFORM_ASSUMPTIONS.

Правила читання (однакові для всіх розкладок):
  * нерозібране значення — помилка (`BadValue`), а не 0, не порожня дата й не втрата рядка;
  * час дати операції береться з файлу до секунди, а якщо файл часу не містить — 00:00:00;
  * валюта — числовий код ISO 4217 з трьох цифр або порожня (= валюта рахунку); буквений код з колонки
    файлу перетворюється на числовий, невідомий код — помилка;
  * дата документа — лише день; порожнє значення в файлі — порожня дата, непорожнє нерозібране — помилка;
  * CSV з лапками: лапки знімаються, `;` усередині лапок не рве поле, подвоєна лапка — одна лапка;
  * кодування текстових форматів — windows-1251;
  * чужі рахунки (власний рахунок рядка ≠ рахунок читання) не відкидаються мовчки: `foreign_accounts`.

Кожен рядок результату — `Row`: номер у джерелі, статус, розібране (`r`) і помилки значень.
"""
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from datetime import datetime
from decimal import Decimal
from typing import Optional

from .util import CUR_NUM, cur_norm, parse_date, q2, read_dbf, read_text_lines, split_csv_quoted, ws

PLATFORM_ASSUMPTIONS = [
    'КодировкаТекста.ANSI = cp1251 (залежить від машини)',
    'Число("1234.56") і Число("1234,56") обидва дають число; Число("") = 0; пробіл усередині числа -> помилка',
    'Сред(s, 0, n) трактується як Сред(s, 1, n)',
    'Дата("дд.мм.рррр г:хх:сс") приймає годину з однією цифрою; будь-який інший зіпсований рядок = помилка',
    "NUL усередині рядка файлу читається як апостроф (у зразку NUL стоїть посеред слова, на місці апострофа)",
]

ENCODING = 'cp1251'     # кодування текстових файлових форматів (windows-1251)


class Skip(Exception):
    """Рядок, який читач пропускає (порожній код у першій колонці)."""


class BadValue(Exception):
    """Нерозібране значення: поле + сире значення."""

    def __init__(self, what, raw):
        super().__init__(what)
        self.what = what
        self.raw = raw


@dataclass
class Row:
    n: int                          # номер у джерелі (з одиниці): рядок файлу / запис DBF / елемент XML
    status: str                     # ok | skip | exc_index | bad
    r: Optional[dict] = None
    errors: list = field(default_factory=list)   # [(що, сире_значення)]


# ----------------------------------------------------------------- допоміжні, «як у 1С»
def mid(s, start, ln):
    if start < 1:
        start = 1
    return s[start - 1:start - 1 + ln]


def sl(x):
    return (x or '').strip()


def num1c(s):
    t = (s or '').strip()
    if t == '':
        return Decimal(0)
    if not re.fullmatch(r'[+-]?\d+(?:[.,]\d+)?', t):
        raise ValueError('num')
    return Decimal(t.replace(',', '.'))


def date1c(s):
    """'дд.мм.рррр[ г:хх[:сс]]' -> datetime; інакше ValueError('date')."""
    t = (s or '').strip()
    m = re.fullmatch(r'(\d{2})\.(\d{2})\.(\d{4})(?: (\d{1,2}):(\d{2})(?::(\d{2}))?)?', t)
    if not m:
        raise ValueError('date')
    try:
        return datetime(int(m.group(3)), int(m.group(2)), int(m.group(1)),
                        int(m.group(4) or 0), int(m.group(5) or 0), int(m.group(6) or 0))
    except ValueError:
        raise ValueError('date')


# ----------------------------------------------------------------- правила читання значень
def split_quoted(line):
    """CSV з лапками: лапки знімаються, `;` усередині лапок не рве поле, подвоєна лапка — одна лапка."""
    return [v for _, v, _ in split_csv_quoted(line)]


def amount_value(raw):
    """Нерозібрана сума — помилка значення (BadValue), а не 0."""
    try:
        return num1c(raw)
    except ValueError:
        raise BadValue('amount', raw)


def date_value(raw_for_parse, raw_shown=None):
    """Нерозібрана дата — помилка значення (BadValue), а не порожня дата й не втрата рядка."""
    try:
        return date1c(raw_for_parse)
    except ValueError:
        raise BadValue('date', raw_shown if raw_shown is not None else raw_for_parse)


def doc_day(raw_for_parse, raw_shown=None):
    """Дата документа — лише день з тексту виду «дд.мм.рррр». Порожнє значення — None (дати документа в файлі
    нема), непорожнє нерозібране — помилка значення."""
    t = sl(raw_for_parse)
    if t == '':
        return None
    try:
        return date1c(mid(t, 1, 10)).date()
    except ValueError:
        raise BadValue('doc_date', raw_shown if raw_shown is not None else raw_for_parse)


def currency_code(raw):
    """Валюта в контракті — числовий код ISO 4217 з трьох цифр або порожня. Буквений код перетворюється на
    числовий. Невідомий код — помилка значення."""
    t = (raw or '').strip()
    if t == '':
        return ''
    if re.fullmatch(r'\d{3}', t):
        return t
    c = CUR_NUM.get(t.upper())
    if c:
        return c
    raise BadValue('currency', raw)


def foreign_accounts(rows, our_accounts):
    """Рядки чужих рахунків не відкидаються мовчки, а йдуть у діагностику.
    -> {рахунок: [номери рядків у джерелі]} для рахунків, яких немає в our_accounts."""
    out = {}
    for row in rows:
        if row.status != 'ok':
            continue
        r = row.r
        a = (r['payer'] if r['dir'] == 'out' else r['recv'])[0]
        if a not in our_accounts:
            out.setdefault(a, []).append(row.n)
    return out


# ----------------------------------------------------------------- розкладки
# Кожна розкладка: f -> dict. Нерозібране значення піднімає BadValue.
def lay_A(f):
    """Акорд, БанкВосток, Райффайзен, Універсал (сімейство A)."""
    if sl(f[0]) == '':
        raise Skip()
    r = {}
    r['num'] = sl(f[11])
    d = sl(f[4])
    # час — з файлу до секунди: «дд.мм.рррр гг:хх:сс»
    ds = mid(d, 1, 2) + '.' + mid(d, 4, 2) + '.' + mid(d, 7, 4) + ' ' + mid(d, 12, 8)
    r['date'] = date_value(ds, d)
    r['doc_date'] = doc_day(f[12])
    s = sl(f[13]).replace('.', ',').replace(' ', '')
    if s == '':
        s = sl(f[14]).replace('.', ',').replace(' ', '')
    r['amount'] = amount_value(s)
    out = sl(f[14]).replace('.', ',').replace(' ', '') == ''
    own = (sl(f[2]), sl(f[0]), sl(f[1]))
    cp = (sl(f[8]), sl(f[9]), sl(f[6]), sl(f[10]))
    r['dir'] = 'out' if out else 'in'
    if out:
        r['payer'] = own + ('',); r['recv'] = cp
    else:
        r['recv'] = own + ('',); r['payer'] = cp
    r['cur'] = currency_code(sl(f[3]))
    r['purpose'] = sl(f[15])
    return r


def _a2(f, us):
    r = {}
    r['num'] = sl(f[11])
    d = sl(f[4])
    tail = (d[-5:] + ':00') if us else d[-8:]     # УкрСиб: у файлі «гг:хх» без секунд; ПроКредит: «гг:хх:сс»
    r['date'] = date_value(mid(d, 1, 2) + '.' + mid(d, 4, 2) + '.' + mid(d, 7, 4) + ' ' + tail, d)
    r['doc_date'] = doc_day(f[12])
    raw_a = sl(f[13]) if sl(f[13]) != '' else sl(f[14])
    r['amount'] = amount_value(raw_a)
    out = sl(f[13]) != ''
    r['dir'] = 'out' if out else 'in'
    mf = (lambda i, j: sl(mid(f[i], 5, 6))) if us else (lambda i, j: sl(f[j]))
    own = (sl(f[2]), sl(f[0]), mf(2, 1))
    cp = (sl(f[8]), sl(f[9]), mf(8, 6), sl(f[10]))
    if out:
        r['payer'] = own + ('',); r['recv'] = cp
    else:
        r['recv'] = own + ('',); r['payer'] = cp
    r['cur'] = currency_code(sl(f[3]))
    r['purpose'] = sl(f[15])
    return r


def lay_A2_procredit(f):
    return _a2(f, False)


def lay_A2_ukrsib(f):
    return _a2(f, True)


def lay_ukrgaz(f):
    if sl(f[0]) == '':
        raise Skip()
    r = {}
    r['num'] = sl(f[5])
    d = sl(f[0])
    # у файлі лише дата, час відсутній: 00:00:00
    r['date'] = date_value(mid(d, 1, 2) + '.' + mid(d, 4, 2) + '.' + mid(d, 7, 4) + ' 00:00:00', d)
    r['doc_date'] = doc_day(f[6])
    s = sl(f[17]).replace('.', ',').replace(' ', '')
    r['amount'] = amount_value(s)
    out = sl(f[7]) == '2'
    r['dir'] = 'out' if out else 'in'
    own = (sl(f[29]), sl(f[3]), sl(f[1]), '')
    cp = (sl(f[30]), sl(f[10]), sl(f[8]), sl(f[11]))
    if out:
        r['payer'], r['recv'] = own, cp
    else:
        r['recv'], r['payer'] = own, cp
    r['cur'] = currency_code(sl(f[16]))
    r['purpose'] = sl(f[19])
    return r


def lay_sens(f):
    r = {}
    if len(sl(f[0])) > 10:       # «Юр. особа»: Альфа 19 колонок
        r['branch'] = 'tov'
        r['num'] = sl(f[10])
        # дата операції — колонка «Дата проведення» (9) + «Час проведення» (13); дата документа — окремо, колонка 14
        d = sl(f[9])
        r['date'] = date_value(mid(d, 1, 2) + '.' + mid(d, 4, 2) + '.' + mid(d, 7, 4) + ' ' + sl(f[13]), d)
        r['doc_date'] = doc_day(f[14])
        r['amount'] = amount_value(sl(f[11]).replace('.', ',').replace(' ', ''))
        out = sl(f[2]) != 'Кредит'
        own = (sl(f[1]), sl(f[16]), sl(f[18]), '')
        cp = (sl(f[4]), sl(f[7]), sl(f[5]), sl(f[6]))
        r['cur'] = currency_code(sl(f[12]))
        r['purpose'] = sl(f[8])
    else:                         # «ФОП»: Альфа ФОП, 17 колонок
        r['branch'] = 'fop'
        r['num'] = sl(f[11])
        d = sl(f[0])
        r['date'] = date_value(mid(d, 1, 2) + '.' + mid(d, 4, 2) + '.' + mid(d, 7, 4), d)
        r['doc_date'] = doc_day(f[12])
        raw_a = sl(f[13]) if sl(f[13]) != '0' else sl(f[14])
        r['amount'] = amount_value(raw_a)
        out = sl(f[13]) != '0'
        own = (sl(f[4]), sl(f[1]), sl(f[3]), '')
        cp = (sl(f[8]), sl(f[9]), sl(f[6]), sl(f[10]))
        r['cur'] = currency_code(sl(f[5]))      # колонка «Валюта» (5); колонка 3 — МФО, не валюта
        r['purpose'] = sl(f[15])
    r['dir'] = 'out' if out else 'in'
    if out:
        r['payer'], r['recv'] = own, cp
    else:
        r['recv'], r['payer'] = own, cp
    return r


def lay_otp(l):
    r = {}
    # межі полів — як у лінії «за назвою» (named.OTP_NEW; позиції з одиниці): номер документа 134 (35) без знака виду
    # документа (132-133), валюта 169 (3), найменування 184 (140) і 324 (140), МФО платника 1 (9), коди 949 (35) і 984 (35),
    # сума 116 (16), призначення 464 (420)
    r['num'] = sl(mid(l, 134, 35))
    ds = mid(l, 1190, 2) + '.' + mid(l, 1188, 2) + '.20' + mid(l, 1186, 2)
    r['date'] = date_value(ds, mid(l, 1186, 6))
    dd = sl(mid(l, 172, 6))                      # дата документа: ггммдд
    r['doc_date'] = doc_day(mid(dd, 5, 2) + '.' + mid(dd, 3, 2) + '.20' + mid(dd, 1, 2) if dd else '', dd)
    r['amount'] = amount_value(mid(l, 116, 16)) / 100
    # «1» -> надходження (за коментарем в коді — «исходящий», але сума йде в «Поступило»)
    r['dir'] = 'in' if sl(mid(l, 115, 1)) == '1' else 'out'
    r['payer'] = (sl(mid(l, 29, 29)), sl(mid(l, 949, 35)), sl(mid(l, 1, 9)), sl(mid(l, 184, 140)))
    r['recv'] = (sl(mid(l, 86, 29)), sl(mid(l, 984, 35)), sl(mid(l, 58, 9)), sl(mid(l, 324, 140)))
    r['cur'] = currency_code(sl(mid(l, 169, 3)))     # валюта з файлу: числовий код ISO 4217 або порожня
    r['purpose'] = sl(mid(l, 464, 420))
    r['op_id'] = sl(mid(l, 1019, 9))             # номер операції банку
    return r


def lay_oschad(d):
    r = {}
    r['num'] = sl(d.get('ndoc'))
    raw = d.get('dt', '')
    pd = parse_date(raw)[0]
    if pd is None:
        raise BadValue('date', raw)
    r['date'] = datetime(pd.year, pd.month, pd.day)
    r['doc_date'] = None                          # поля дати документа в файлі немає
    raw_a = d.get('summa', '').replace(' ', '').replace('\xa0', '')
    r['amount'] = amount_value(raw_a)
    out = int(sl(d.get('dk') or '0')) == 0
    r['dir'] = 'out' if out else 'in'
    own = (sl(d.get('acccli')), sl(d.get('okpocli')), sl(d.get('mfocli')), '')
    cp = (sl(d.get('acccor')), sl(d.get('okpocor')), sl(d.get('mfocor')), sl(d.get('namecor')))
    if out:
        r['payer'], r['recv'] = own, cp
    else:
        r['recv'], r['payer'] = own, cp
    r['cur'] = currency_code(sl(d.get('val')))
    r['purpose'] = (d.get('nazn') or '').strip()
    r['op_id'] = sl(d.get('uetr'))                # 17-польовий файл: uetr — ідентифікатор операції; у 16-польовому поля немає
    return r


def lay_pivd(a):
    r = {}
    r['num'] = a.get('DOCUMENTNO', '')
    dd = a.get('DOCUMENTDATE', '')
    # дата операції — день і час BOOKEDDATE (ррррммддTчч:мм:сс); дата документа — DOCUMENTDATE, окремо
    bk = a.get('BOOKEDDATE', '')
    ds = mid(bk, 7, 2) + '.' + mid(bk, 5, 2) + '.' + mid(bk, 1, 4) + ' ' + mid(bk, 10, 8)
    r['date'] = date_value(ds.strip(), bk)
    r['doc_date'] = doc_day(mid(dd, 7, 2) + '.' + mid(dd, 5, 2) + '.' + mid(dd, 1, 4) if sl(dd) else '', dd)
    r['amount'] = amount_value(a.get('SUMMA', '')) / 100
    out = a.get('OPERATIONID') == '0'
    r['dir'] = 'out' if out else 'in'
    own = (sl(a.get('IBAN')), sl(a.get('IDENTIFYCODE')), sl(a.get('BANKID')), '')
    cp = (sl(a.get('CORRIBAN')), sl(a.get('CORRIDENTIFYCODE')), sl(a.get('CORRBANKID')), sl(a.get('CORRCONTRAGENTSNAME')))
    if out:
        r['payer'], r['recv'] = own, cp
    else:
        r['recv'], r['payer'] = own, cp
    r['cur'] = currency_code(a.get('CURRENCYID', ''))
    r['purpose'] = (a.get('PLATPURPOSE', '') or '').replace('\n', ' ').strip()
    r['op_id'] = sl(a.get('DOCUMENTBRANCHID'))    # номер операції банку; атрибута немає - порожньо
    return r


# назва розкладки -> (функція, вид контейнера, ім'я обробки, за якою складено розкладку)
LAYOUTS = {
    'A': (lay_A, 'csv', 'Акорд/БанкВосток/Райффайзен/Універсал'),
    'A2_procredit': (lay_A2_procredit, 'csv', 'ПроКредит'),
    'A2_ukrsib': (lay_A2_ukrsib, 'csv', 'УкрСиб'),
    'ukrgaz': (lay_ukrgaz, 'csv', 'УкрГаз'),
    'sens': (lay_sens, 'csv', 'Сенс'),
    'otp': (lay_otp, 'lines', 'ОТП'),
    'oschad': (lay_oschad, 'dbf', 'Ощад'),
    'pivd': (lay_pivd, 'xml', 'Південний'),
}


# ----------------------------------------------------------------- запуск на файлі
def _run(lay, f, n, status_list):
    try:
        r = lay(f)
        status_list.append(Row(n, 'ok', r))
    except Skip:
        status_list.append(Row(n, 'skip'))
    except IndexError:
        status_list.append(Row(n, 'exc_index'))
    except BadValue as e:
        status_list.append(Row(n, 'bad', None, [(e.what, e.raw)]))
    except ValueError as e:
        status_list.append(Row(n, 'exc_' + str(e)))


def emulate(data, layout, skip_first=True):
    """data — bytes файлу (для XML — також); layout — ключ LAYOUTS. -> список Row."""
    lay, kind, _ = LAYOUTS[layout]
    res = []
    if kind == 'csv':
        lines, _ = read_text_lines(data, ENCODING)
        for n, l in enumerate(lines, 1):
            if l.strip() == '' or (skip_first and n == 1):
                continue
            _run(lay, split_quoted(l), n, res)
    elif kind == 'lines':
        lines, _ = read_text_lines(data, ENCODING)
        for n, l in enumerate(lines, 1):
            if l.strip() == '':
                continue
            _run(lay, l, n, res)
    elif kind == 'dbf':
        # контейнер ЗаписиDBF продукту: NUL -> апостроф, справа знімаються лише пробіли, номер запису фізичний
        fields, recs, meta = read_dbf(data, enc=ENCODING)
        for n, r0 in zip(meta['numbers'], recs):
            _run(lay, {k.lower(): v for k, v in r0.items()}, n, res)
    elif kind == 'xml':
        root = ET.fromstring(data)
        for n, e in enumerate(root.iter('ROW'), 1):
            _run(lay, e.attrib, n, res)
    else:
        raise ValueError(kind)
    return res


# ----------------------------------------------------------------- порівняння з розбором «за назвою»
# Ключові поля: час дати операції (до секунди), валюта (де розкладка її читає) і дата документа звіряються
# з тим, що лінія «за назвою» читає з колонки файлу за назвою.
KEY_FIELDS = ('номер', 'дата(=операції)', 'час(до секунди)', 'сума', 'напрям', 'рах.платника', 'рах.одержувача',
              'валюта', 'дата(=документа)', 'ідентифікатор операції',
              'код платника', 'МФО платника', 'код одержувача', 'МФО одержувача', 'призначення', 'назва контрагента')


def _mfo_named(acc, mfo):
    """МФО за лінією «за назвою»: колонка/атрибут МФО, а коли формат її не має (УкрСиб) — знаки 5-10 IBAN (правило «МФО з IBAN»,
    R-2 Р-2-5): назву колонки для такого формату оракул не читає, але правило незалежне від розкладки."""
    m = ws(mfo)
    if m:
        return m
    a = ws(acc).upper()
    return a[4:10] if a.startswith('UA') and len(a) >= 10 else ''


def compare(emu, ops):
    """Порівняння по рядках (однаковий порядок і кількість у обох списках, крім skip).
    -> (статуси, збіги по полях, всього по полях, рядків з усіма ключовими полями, кількість пар, збої ключових).
    Валюта звіряється лише там, де розкладка її читає (ОТП: порожня = валюта рахунку, розкладка валюти не читає).
    Час: лінія «за назвою» без часу означає, що файл часу не містить, тобто 00:00:00."""
    from collections import Counter
    st = Counter(x.status for x in emu)
    fld, tot, keyfail = Counter(), Counter(), Counter()
    allkey = 0
    o_iter = iter(ops)
    pairs = []
    for x in emu:
        if x.status == 'skip':
            next(o_iter, None)
            continue
        o = next(o_iter, None)
        if o is None:
            break
        pairs.append((x, o))
    for x, o in pairs:
        if x.status != 'ok':
            continue
        r = x.r
        pay = (o.own_acc, o.own_edrpou, o.own_mfo, '') if o.direction == 'out' else (o.cp_acc, o.cp_edrpou, o.cp_mfo, o.cp_name)
        rec = (o.cp_acc, o.cp_edrpou, o.cp_mfo, o.cp_name) if o.direction == 'out' else (o.own_acc, o.own_edrpou, o.own_mfo, '')
        rd = r['date'].date() if r['date'] else None
        checks = {
            'номер': ws(r['num']) == ws(o.doc_no),
            'дата(=операції)': rd == o.date,
            'час(до секунди)': r['date'].strftime('%H:%M:%S') == (o.time or '00:00:00'),
            'дата(=документа)': r['doc_date'] == o.doc_date,
            'сума': q2(r['amount']) == q2(o.amount),
            'напрям': r['dir'] == o.direction,
            'рах.платника': ws(r['payer'][0]) == ws(pay[0]),
            'код платника': ws(r['payer'][1]) == ws(pay[1]),
            'МФО платника': ws(r['payer'][2]) == _mfo_named(pay[0], pay[2]) if _mfo_named(pay[0], pay[2]) or ws(r['payer'][2]) else True,
            'рах.одержувача': ws(r['recv'][0]) == ws(rec[0]),
            'код одержувача': ws(r['recv'][1]) == ws(rec[1]),
            'МФО одержувача': ws(r['recv'][2]) == _mfo_named(rec[0], rec[2]) if _mfo_named(rec[0], rec[2]) or ws(r['recv'][2]) else True,
            'призначення': ws(r['purpose']) == ws(o.purpose),
            'призначення (ігн. лапки)': ws(r['purpose']).replace('"', '') == ws(o.purpose).replace('"', ''),
            'призначення (ігн. лапки і «;»)': ws(r['purpose']).replace('"', '').replace(';', '') == ws(o.purpose).replace('"', '').replace(';', ''),
            'призначення містить «;»': ';' in o.purpose,
        }
        if r.get('cur') is not None:
            checks['валюта'] = cur_norm(r['cur']) == o.currency
        if r.get('op_id') is not None:        # лише там, де розкладка читає ідентифікатор операції
            checks['ідентифікатор операції'] = ws(r['op_id']) == ws(o.bank_id)
        if o.direction == 'out' and len(r['recv']) > 3:
            checks['назва контрагента'] = ws(r['recv'][3]) == ws(o.cp_name)
            checks['назва контрагента (ігн. лапки)'] = ws(r['recv'][3]).replace('"', '') == ws(o.cp_name).replace('"', '')
        elif o.direction == 'in' and len(r['payer']) > 3:
            checks['назва контрагента'] = ws(r['payer'][3]) == ws(o.cp_name)
            checks['назва контрагента (ігн. лапки)'] = ws(r['payer'][3]).replace('"', '') == ws(o.cp_name).replace('"', '')
        for k, v in checks.items():
            tot[k] += 1
            fld[k] += int(v)
        key = [k for k in KEY_FIELDS if k in checks]
        if all(checks[k] for k in key):
            allkey += 1
        else:
            for k in key:
                if not checks[k]:
                    keyfail[k] += 1
    return st, fld, tot, allkey, len(pairs), keyfail
