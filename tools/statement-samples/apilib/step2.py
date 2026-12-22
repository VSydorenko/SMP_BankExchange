# -*- coding: utf-8 -*-
"""Перевірки D22 а / б / в для знеособлених записів відповідей API (Step 2 задачі 2 плану 05а) і випуск еталонів.

Кожна перевірка повертає словник лише з кількостей і назв полів (значень немає) і список `problems` (шлях поля, не значення);
команда CLI перетворює непорожній `problems` на ненульовий код виходу.

* **а** -- жодне чутливе значення сирого запису не трапляється в знеособленому: по байтах розкодованих тіл і файлів запису, в
  усіх кодуваннях (UTF-8, UTF-16LE/BE, cp1251, cp866, `\\uXXXX` великими й малими, URL-кодування, Base64 зі зсувами 0/1/2),
  по розкодованих рядках JSON і по шляхах і запитах. Чутливе -- значення полів з роллю не KEEP (`schema.py`), їхні похідні
  (хвіст 14 цифр IBAN, ядро номера), числа від 5 цифр і власні назви з імен та призначень. Контроль: та сама перевірка на
  сирому записі мусить дати збіги (інакше вона нічого не доводить).
* **б** -- структура та сама: скелет тіла (ключі, порядок, типи, довжини масивів, пробіли) побайтово однаковий, значення KEEP
  не змінилися, замінені мають ту саму форму (довжина й клас символів для кодів, рахунків, ідентифікаторів; «порожнє /
  непорожнє» для назв і призначень), кодування тіла те саме, послідовність обмінів, статуси й заголовки ті самі.
* **в** -- оракул (обидва режими) на сирому й знеособленому читанні дає ті самі значення в усіх полях, крім замінених; замінене
  поле мусить дорівнювати значенню з мапи (мапа лише читається).

Ґенератори, мапа й сторож -- `sslib` (`gen.Fakes`, `guard`); тут їх використано, не скопійовано."""
import base64
import dataclasses
import json
import os
import re
import urllib.parse

from sslib import cfg as cfgmod, gen, guard
from sslib.checks import DIG, WORD
from sslib.util import ws

from . import anonymize as A, common as C, etalon, expected, jsonspan, readings as RD, recording as R, schema
from .synth import BANK_KEYS

SEP = b'\n\xff\xfe\x00SEP\x00\n'
MIN_WHOLE = 8                        # найкоротший «цілий» токен для пошуку підрядком
MIN_WHOLE_POSITIONAL = 6             # довші за це незмінені на своєму місці значення -- збіг; коротші лише рахуються
NAME_ROLES = ('NAME', 'BANKNAME', 'PURPOSE')


class CheckError(Exception):
    """Збій самої перевірки (відсутній файл тощо)."""


def raw_dir_of(raw_root, bank, label):
    return os.path.join(raw_root, bank, label)


def anon_dir_of(anon_root, bank):
    return os.path.join(anon_root, bank)


def map_path_of(map_dir, bank):
    return os.path.join(map_dir, bank + '.json')


def shape(s):
    """Форма рядка: цифра -> 9, велика літера -> A, мала -> a, решта як є."""
    return ''.join('9' if c.isdigit() else ('A' if c.isupper() else ('a' if c.isalpha() else c)) for c in s)


# ======================================================================== (а)
def variants(t):
    """Усі подання токена в байтах: кодування, JSON-екранування, URL, Base64 зі зсувами."""
    out = set()
    out.add(t.encode('utf-8'))
    out.add(t.encode('utf-16le'))
    out.add(t.encode('utf-16be'))
    for enc in ('cp1251', 'cp866'):
        try:
            out.add(t.encode(enc))
        except UnicodeEncodeError:
            pass
    esc = json.dumps(t, ensure_ascii=True)[1:-1]
    out.add(esc.encode('ascii'))
    out.add(re.sub(r'\\u([0-9a-f]{4})', lambda m: '\\u' + m.group(1).upper(), esc).encode('ascii'))
    for q in (urllib.parse.quote(t, safe=''), urllib.parse.quote_plus(t)):
        out.add(q.encode('ascii'))
        out.add(re.sub(r'%([0-9A-F]{2})', lambda m: '%' + m.group(1).lower(), q).encode('ascii'))
    for base in (t.encode('utf-8'), t.encode('utf-16le')):
        for shift in (0, 1, 2):
            enc = base64.b64encode(b'\x00' * shift + base).decode('ascii')
            cut = -(-8 * shift // 6)
            core = enc[cut:len(enc) - 2]
            if len(core) >= 8:
                out.add(core.encode('ascii'))
    return {v for v in out if len(v) >= MIN_WHOLE}


def derived_acc(v):
    """Похідні чутливі токени рахунку: хвіст 14 цифр і ядро IBAN."""
    out = set()
    if re.fullmatch(r'UA\d{27}', v):
        out |= {v[-14:], v[10:], v[10:].lstrip('0')}
    return {x for x in out if x}


class Sensitive:
    """Чутливі токени одного запису. Лічильники -- у `counts()`; значень не друкує."""

    def __init__(self):
        self.whole = set()            # цілі значення й похідні (пошук підрядком)
        self.nums = set()             # числа від 5 цифр
        self.names = set()            # власні назви (слова з великої літери)
        self.positional = []          # [(індекс обміну, шлях у дереві, роль, значення)] -- для порівняння на своєму місці
        self.person = set()           # значення полів-осіб (`PERSON_FIELDS`) і їхні похідні (ініціали, «Прізвище І.Б.»): підрядок без нижньої межі довжини, без регістру, БЕЗ винятку `exempt`
        self.short = set()            # цілі значення ролей ID / ACC / NAME коротші за MIN_WHOLE (не більш як 2 різних символи -- винятком): пошук у значеннях полів, без нижньої межі довжини
        self.short_ids = set()        # ЦИФРОВІ значення ролі ID довжиною <= `A.SHORT_ID_MAX` (не більш як 2 різних символи -- винятком): (а) шукає їх лише ЦІЛИМ значенням поля (будь-якого, включно з KEEP, шляху, запиту), підрядком -- ні
        self.alpha_numbers = set()    # сирі буквені номери документів ПУМБ (роль ID за формою, `schema.DOC_NUMBER_FIELDS`): підрядком (як усі ID) і, на відміну від решти коротких, ЗАВЖДИ збіг, якщо лишились на своєму місці
        self.generic = set()          # загальні фрази словника замін
        self.pair_exempt = {}         # токен -> {поля, у яких він МОЖЕ лишитися}: вузькі винятки за парою полів
        self.pair_counts = {}         # назва пари -> кількість випадків у сирому записі (іде у звіт)

    def exempt(self, v):
        """Не витік: значення не більш як з ДВОХ різних символів (нульовий «неіснуючий» рахунок, круглі суми на кшталт 1 і вісім нулів: такий рядок не ідентифікує, а як фрагмент
        base64 трапляється в чужих тілах) і загальна фраза, яку генератор видає сам. ЄДИНИЙ виняток такого роду; він названий тут і в README інструменту. Решта винятків -- лише за ПАРОЮ полів (`PAIRS`), див. `pair_leaks`."""
        v = str(v).strip()
        return len(set(v)) <= 2 or v in self.generic

    def counts(self):
        return {'whole': len(self.whole), 'nums': len(self.nums), 'names': len(self.names), 'positional': len(self.positional)}


# Винятки (а) за парою полів: (назва пари, поле-джерело(а), поля KEEP, де значення МОЖЕ лишитися за політикою D22).
# Обороти/залишки дня дорівнюють сумі єдиної операції (SUM / SUM_E, KEEP): це роль SCRAMBLE (гроші), не ID/ACC/NAME. Поза цими полями значення -- витік.
# DLR ПриватБанку (роль ID), що стоїть підрядком у NUM_DOC, винятком БІЛЬШЕ НЕ Є (раніше було `DLR_in_NUM_DOC`): знеособлювач замінює його в NUM_DOC тією ж заміною з мапи.
PAIRS = (('turnover_equals_SUM', ('balanceIn', 'balanceInEq', 'balanceOut', 'balanceOutEq', 'turnoverCred', 'turnoverCredEq',
                                  'turnoverDebt', 'turnoverDebtEq'), ('SUM', 'SUM_E')),)

# ПУМБ (A6, рішення консультанта; за прецедентом `turnover_equals_SUM`): значення SCRAMBLE-поля залишку/обороту (`PUMB_PAIR_SOURCES`: `/account` і шапка period-transactions)
# МОЖЕ лишитися лише в `amount` ДОКУМЕНТА searcher і `amount` ТРАНЗАКЦІЇ period-transactions (KEEP; A7), і більше ніде: будь-де ще (інше поле, зокрема `number`/`documentNumber`,
# шлях, запит, тіло запиту) -- `pair_leaks`, червоне. Причина: сума єдиного документа/транзакції дорівнює залишку чи обороту (збіг значень, не зв'язок полів); суму оракул мусить бачити як є.
PUMB_PAIR_SOURCES = frozenset({'balance', 'rest', 'holds', 'balanceUah', 'restUah', 'holdsUah', 'forecast', 'inWork', 'forecastWithHolds', 'restWithHolds',
                               'restWithHoldsUah', 'transactionHolds', 'transactionHoldsUah', 'inSaldo', 'outSaldo', 'debitTurn', 'creditTurn'})
PUMB_PAIR_NAME = 'pumb_balance_equals_amount'


def collect_pumb_pair(sens, sources, money):
    """Токен-джерело (значення поля з `PUMB_PAIR_SOURCES`, що вже є в `sens.whole` і не тривіальне) стоїть підрядком у `amount` документа -> дозволено лише в `amount`."""
    for v in sources:
        if v in sens.whole and not sens.exempt(v) and any(v in m for m in money):
            sens.pair_exempt.setdefault(v, set()).add('amount')
            sens.pair_counts[PUMB_PAIR_NAME] = sens.pair_counts.get(PUMB_PAIR_NAME, 0) + 1


def collect_pairs(sens, objs):
    """Вузькі винятки за парою полів в ОДНОМУ об'єкті/рядку (`objs`: {(обмін, шлях): {поле: значення}})."""
    money = {v for f in objs.values() for k in ('SUM', 'SUM_E') if (v := f.get(k))}
    for f in objs.values():
        for k in PAIRS[0][1]:
            v = (f.get(k) or '').strip()
            if v and v in money:
                sens.pair_exempt.setdefault(v, set()).update(PAIRS[0][2])
                sens.pair_counts['turnover_equals_SUM'] = sens.pair_counts.get('turnover_equals_SUM', 0) + 1


def pair_leaks(bank, rec, pair_exempt):
    """Скільки разів токен із вузького винятку стоїть ПОЗА дозволеними полями (будь-яке інше поле, шлях, запит) -- це витік."""
    if not pair_exempt:
        return 0
    n = 0
    for ex in rec.exchanges:
        req = ex['request']
        flat = urllib.parse.unquote(req['path'] + '?' + req['query'])
        n += sum(1 for t in pair_exempt if t in flat)
        leaves = list(A.request_body(bank, ex)[1])
        if ex['response']:
            try:
                leaves += schema.leaves(bank, req['path'], ex['response']['status'], jsonspan.parse(R.body_text(ex)))
            except jsonspan.JsonSpanError:
                pass
        for role, nd, where in leaves:
            if nd.kind == 'lit':
                continue
            field = next((w for w in reversed(where) if isinstance(w, str)), '')
            for t, allowed in pair_exempt.items():
                if field not in allowed and t in nd.value:
                    n += 1
    return n


# Поля KEEP, чиї числа (від 5 цифр) виключаються з перевірки (а): ЛИШЕ суми, дати/моменти й номери документів -- публічні за природою значення, що можуть
# випадково збігтись із числом чутливого поля (сума в призначенні платежу, залишок єдиної операції). Не входять: МФО (AUT_*_MFO), коди й ідентифікатори,
# текстові поля (message, brnm, ...). Перелік явний: нове поле KEEP винятку не має, доки його сюди не внесено.
KEEP_NUM_FIELDS = {
    'privat': frozenset({'SUM', 'SUM_E', 'NUM_DOC', 'DAT_KL', 'DAT_OD', 'DATE_TIME_DAT_OD_TIM_P', 'TIM_P', 'dpd', 'date_close_acc',
                         'date_open_acc_reg', 'date_open_acc_sys', 'date_final_statement', 'server_date_time', 'today', 'lastday', 'work_balance'}),
    'mono-corp': frozenset({'amount', 'time', 'completedTime', 'date'}),
    'mono-fop': frozenset({'amount', 'operationAmount', 'cashbackAmount', 'time'}),
    # ПУМБ: суми, дати/моменти й номери документів -- публічні за природою, як NUM_DOC / SUM / DAT_* ПриватБанку. МФО, коди, ідентифікатори й текстові поля -- не входять.
    'pumb': frozenset({'amount', 'number', 'documentNumber', 'date', 'createdOn', 'operationDate', 'documentDate', 'processDate', 'lastActivity',
                       'dateFrom', 'dateTo', 'fromDate', 'toDate',
                       'openDate', 'operationDateWithMillis'}),     # A5 (run1b): дата, як `operationDate` (`createdOn` уже в переліку)
}

# Поля-особи (роль NAME, НЕ KEEP): їхні значення шукаються у знеособленому записі підрядком без нижньої межі довжини (див. `person_tokens`).
PERSON_FIELDS = {'pumb': frozenset({'userIdentity', 'responsible', 'firstSignature', 'secondSignature'})}
_INITIALS_RX = re.compile(r'(?<![^\W\d_])([^\W\d_])\.\s?([^\W\d_])\.?(?![^\W\d_])')


def person_tokens(value):
    """Токени пошуку для значення поля-особи, у нижньому регістрі: саме значення (без нижньої межі довжини, від 2 символів), його слова від 4 літер,
    ініціали («І.Б.», «І. Б.», «І.Б») і форми «Прізвище І.Б.» / «І.Б. Прізвище», виведені з ПІБ і з готових ініціалів. Виняток один -- токени з
    одного символу (одна літера ідентифікатора не є ідентифікатором)."""
    v = ' '.join(str(value).split())
    out = {v}
    words = WORD.findall(v)
    out |= {w for w in words if len(w) >= 4}
    pairs = {(m.group(1), m.group(2)) for m in _INITIALS_RX.finditer(v)}
    if len(words) >= 2 and len(words[0]) >= 2:
        ini = [w[0] for w in words[1:]]
        sur = words[0]
        out.add('%s %s.' % (sur, ini[0]))
        if len(ini) >= 2:
            pairs.add((ini[0], ini[1]))
            for a, b in ((ini[0], ini[1]),):
                out |= {'%s %s.%s.' % (sur, a, b), '%s %s. %s.' % (sur, a, b), '%s %s.%s' % (sur, a, b), '%s.%s. %s' % (a, b, sur), '%s. %s. %s' % (a, b, sur)}
    for a, b in pairs:
        out |= {'%s.%s.' % (a, b), '%s. %s.' % (a, b), '%s.%s' % (a, b)}
    return {x.casefold() for x in out if len(x) >= 2}


def collect(bank, rec, cfg):
    sens = Sensitive()
    keep_nums = set()
    objs = {}
    allowed = {w.casefold() for w in list(cfg.get('allowed_words', [])) + list(cfg.get('guard_allowed_words', [])) +
               list(cfg.get('api_guard_allowed_words', []))}
    texts = []                                  # (роль, значення)
    pumb_sources, pumb_money = set(), set()     # ПУМБ: значення полів залишків/оборотів і `amount` документів searcher (пара-виняток `PUMB_PAIR_NAME`)
    for idx, ex in enumerate(rec.exchanges):
        req = ex['request']
        segs = req['path'].split('/')
        for i, role in A.path_segments(bank, req['path']).items():
            texts.append((role, segs[i]))
            sens.positional.append((idx, ('path', i), role, segs[i]))
        for k, _, v in A.query_pairs_raw(req['query']):
            if bank == 'privat' and k in ('acc', 'followId'):
                role = 'ACC' if k == 'acc' else 'ID'
                texts.append((role, v))
                sens.positional.append((idx, ('query', k), role, v))
        leaves = [('reqbody', x) for x in A.request_body(bank, ex)[1]]            # тіло запиту: ті самі ролі, та сама мапа
        if ex['response']:
            root = jsonspan.parse(R.body_text(ex))
            leaves += [('body', x) for x in schema.leaves(bank, req['path'], ex['response']['status'], root)]
        for part, (role, nd, where) in leaves:
            if nd.kind == 'lit':
                continue
            val = nd.value
            if nd.kind == 'str' and where and isinstance(where[-1], str):
                objs.setdefault((idx, part, tuple(where[:-1])), {})[where[-1]] = val
            field = next((w for w in reversed(where) if isinstance(w, str)), '')
            if bank == 'pumb' and part == 'body' and nd.kind in ('str', 'num'):
                if field in PUMB_PAIR_SOURCES:
                    pumb_sources.add(str(val).strip())
                elif field == 'amount' and req['path'].endswith(('/document/searcher', '/document/period-transactions')):
                    pumb_money.add(str(val).strip())
            if role == 'KEEP':
                # число з поля KEEP виключається з (а) лише для явного переліку полів банку (`KEEP_NUM_FIELDS`); поле іншого роду винятку не має
                if field in KEEP_NUM_FIELDS.get(bank, ()):
                    keep_nums |= set(DIG.findall(str(val)))
                continue
            if val == '' or (nd.kind == 'str' and val.strip() == ''):
                continue
            if nd.kind == 'str' and role == 'NAME' and field in PERSON_FIELDS.get(bank, ()):
                sens.person |= person_tokens(val)
            if role == 'ID' and nd.kind == 'str' and field in schema.DOC_NUMBER_FIELDS.get(bank, ()) and any(c.isalpha() for c in val):
                sens.alpha_numbers.add(val.strip())
            texts.append((role, val.strip() if nd.kind == 'str' else val))
            sens.positional.append((idx, (part,) + tuple(where), role, val))
    for role, v in texts:
        if role == 'ID' and A.is_short_numeric_id(v):
            if len(set(v.strip())) > 2:
                sens.short_ids.add(v.strip())          # 4-значне число підрядком будь-де збігається з датами й сумами: пошук підрядком -- шум, не захист (README)
        elif role in ('ID', 'ACC', 'NAME', 'BANKNAME') and 0 < len(v.strip()) < MIN_WHOLE and len(set(v.strip())) > 2:
            sens.short.add(v.strip())
        if role in ('ID', 'ACC', 'CODE', 'SCRAMBLE') and len(v) >= MIN_WHOLE:
            sens.whole.add(v)
        if role == 'ACC':
            sens.whole |= {x for x in derived_acc(v) if len(x) >= MIN_WHOLE}
        if role in NAME_ROLES and len(v) >= (MIN_WHOLE if role != 'PURPOSE' else 12):
            sens.whole.add(v)
        for t in DIG.findall(v):
            if len(set(t)) > 1:
                sens.nums.add(t)
        if role in NAME_ROLES:
            for w in WORD.findall(v):
                if len(w) >= 4 and w[0].isupper() and w.casefold() not in allowed and w.casefold() not in A.GEN_WORDS:
                    sens.names.add(w)
    sens.nums -= keep_nums
    sens.generic = {x for lst in gen.PHRASES.values() for x in lst} | {x for lst in gen.SHORT.values() for x in lst}
    collect_pairs(sens, objs)
    collect_pumb_pair(sens, pumb_sources, pumb_money)
    sens.whole = {t for t in sens.whole if not sens.exempt(t) and t not in sens.pair_exempt}
    return sens


def _strings_blob(text):
    """ Усі ключі й рядкові/числові значення JSON-тексту (розкодовані екранування) через новий рядок, UTF-8. Не JSON -> JsonSpanError."""
    root = jsonspan.parse(text)
    strings = []

    def walk(nd):
        if nd.kind == 'obj':
            for k, v in nd.items:
                strings.append(k)
                walk(v)
        elif nd.kind == 'arr':
            for v in nd.items:
                walk(v)
        elif nd.kind in ('str', 'num'):
            strings.append(nd.value)
    walk(root)
    return '\n'.join(strings).encode('utf-8')


def haystacks(directory, bank):
    """Байти запису з диска й похідні подання: (великий блоб для пошуку підрядком, блоб для лексем).
    Блоб лексем не містить Base64 (випадкові п'ятицифрові серії в Base64 дали б хибні збіги)."""
    rec = R.Recording.from_dir(directory)
    sub, lex = [], []
    for name in sorted(os.listdir(directory)):
        if name.endswith('.json'):
            with open(os.path.join(directory, name), 'rb') as f:
                sub.append(f.read())
    for ex in rec.exchanges:
        req = ex['request']
        decoded = urllib.parse.unquote(req['path'] + '?' + req['query'])
        sub.append(decoded.encode('utf-8'))
        lex.append(decoded.encode('utf-8'))
        rb = R.request_body_bytes(ex)
        if rb is not None:                                  # тіло запиту: байти (розкодовані з Base64) і рядки JSON, як у відповіді
            sub.append(rb)
            lex.append(rb)
            try:
                blob = _strings_blob(rb.decode('utf-8'))
                sub.append(blob)
                lex.append(blob)
            except (UnicodeDecodeError, jsonspan.JsonSpanError):
                pass
        if ex['response']:
            body = R.body_bytes(ex)
            sub.append(body)
            lex.append(body)
            try:
                blob = _strings_blob(R.body_text(ex))
            except jsonspan.JsonSpanError:
                continue
            sub.append(blob)
            lex.append(blob)
        else:
            sub.append(ex['failure']['text'].encode('utf-8'))
    return SEP.join(sub), SEP.join(lex)


def scan_whole(blob, tokens):
    """Токени (рядки), що трапляються в блобі в будь-якому поданні. Індекс за 8-байтовим префіксом -- один прохід."""
    idx = {}
    tokens = sorted(tokens)
    for tid, t in enumerate(tokens):
        for nb in variants(t):
            idx.setdefault(nb[:MIN_WHOLE], []).append((nb, tid))
    found = set()
    for i in range(len(blob) - MIN_WHOLE + 1):
        lst = idx.get(blob[i:i + MIN_WHOLE])
        if lst:
            for nb, tid in lst:
                if blob.startswith(nb, i):
                    found.add(tid)
    return {tokens[t] for t in found}


def scan_lexemes(blob, nums, names):
    """Числа й слова сторожа (`sslib.guard.decodings`): точний збіг серії цифр / слова."""
    got_nums, got_names = set(), set()
    for text in guard.decodings(blob):
        got_nums |= {t for t in DIG.findall(text) if t in nums}
        got_names |= {t for t in WORD.findall(text) if t in names}
    return got_nums, got_names


def scan_short(rec, tokens):
    """Короткі (< MIN_WHOLE) значення ролей ID / ACC / NAME у БУДЬ-ЯКОМУ полі знеособленого запису: шлях і запит (розкодовані), текст збою, кожне рядкове значення ТІЛА ЗАПИТУ й тіла відповіді (після JSON-розкодування екранувань), підрядком і без нижньої межі довжини.. -> множина знайдених токенів (значень не друкуємо)."""
    return _scan_texts(rec, tokens, False)


def scan_short_ids(rec, tokens):
    """Короткі цифрові ID (`Sensitive.short_ids`): ЦІЛЕ значення будь-якого поля знеособленого запису (тіло відповіді й тіло запиту -- рядок чи число, включно з полями KEEP на кшталт
    `number`, `documentNumber`), сегмента шляху чи значення параметра запиту. Підрядок не шукається. -> множина знайдених токенів (значень не друкуємо)."""
    found = set()
    if not tokens:
        return found

    def hit(v):
        v = str(v).strip()
        if v in tokens:
            found.add(v)

    def walk(o):
        if isinstance(o, dict):
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
        elif o is not None and not isinstance(o, bool):
            hit(o)

    for ex in rec.exchanges:
        req = ex['request']
        for seg in urllib.parse.unquote(req['path']).split('/'):
            hit(seg)
        for _, _, v in A.query_pairs_raw(req['query']):
            hit(urllib.parse.unquote(v))
        rtext = R.request_body_bytes(ex)
        if rtext is not None:
            try:
                walk(json.loads(rtext.decode('utf-8', errors='replace')))
            except ValueError:
                pass
        if ex['response']:
            try:
                walk(json.loads(R.body_text(ex)))
            except ValueError:
                pass
    return found


def scan_person(rec, tokens):
    """Значення полів-осіб і їхні похідні (`person_tokens`, нижній регістр) у БУДЬ-ЯКОМУ тексті запису (шлях, запит, текст збою, рядки тіла запиту й
    відповіді), підрядком без нижньої межі довжини й без регістру. -> множина знайдених токенів."""
    return _scan_texts(rec, tokens, True)


def _scan_texts(rec, tokens, fold):
    found = set()
    if not tokens:
        return found

    def hit(text):
        if fold:
            text = text.casefold()
        for t in tokens:
            if t in text:
                found.add(t)

    def walk(o):
        if isinstance(o, dict):
            for k, v in o.items():
                hit(str(k))
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
        elif isinstance(o, str):
            hit(o)
        elif o is not None:
            hit(str(o))
    for ex in rec.exchanges:
        req = ex['request']
        hit(urllib.parse.unquote(req['path'] + '?' + req['query']))
        rtext = R.request_body_bytes(ex)                    # тіло запиту: рядки JSON (а не лише Base64 у файлі)
        if rtext is not None:
            rtext = rtext.decode('utf-8', errors='replace')
            try:
                walk(json.loads(rtext))
            except ValueError:
                hit(rtext)
        if not ex['response']:
            hit(ex['failure']['text'])
            continue
        text = R.body_text(ex)
        try:
            walk(json.loads(text))
        except ValueError:
            hit(text)
    return found


def check_a(bank, raw_dir, anon_dir, cfg=None, control=False):
    """Перевірка (а). `control=True` -- та сама перевірка, але «знеособлений» запис = сирий: мусить дати збіги."""
    cfg = cfg or cfgmod.load()
    raw = R.Recording.from_dir(raw_dir)
    sens = collect(bank, raw, cfg)
    target = raw_dir if control else anon_dir
    sub, lex = haystacks(target, bank)
    whole = scan_whole(sub, sens.whole)
    nums, names = scan_lexemes(lex, sens.nums, sens.names)
    unchanged_long = unchanged_short = unchanged_short_id = unchanged_alpha = misaligned = 0
    if not control:
        anon = R.Recording.from_dir(anon_dir)
        pos_anon = positional_values(bank, anon)
        for idx, where, role, val in sens.positional:
            av = pos_anon.get((idx, where))
            if av is None:
                misaligned += 1
            elif av == val and (not sens.exempt(val) or str(val).strip() in sens.alpha_numbers):
                if len(str(val)) >= MIN_WHOLE_POSITIONAL:
                    unchanged_long += 1
                elif str(val).strip() in sens.alpha_numbers:
                    unchanged_alpha += 1                    # буквений номер документа на своєму місці -- збіг за будь-якої довжини
                elif role == 'ID' and A.is_short_numeric_id(str(val)):
                    unchanged_short_id += 1                 # короткий цифровий ID на своєму місці -- збіг (а не лише довідка)
                else:
                    unchanged_short += 1
    pair = pair_leaks(bank, R.Recording.from_dir(target), sens.pair_exempt)
    target_rec = R.Recording.from_dir(target)
    short = scan_short(target_rec, sens.short)
    short_ids = scan_short_ids(target_rec, sens.short_ids)
    person = scan_person(target_rec, sens.person)
    hits = len(whole) + len(nums) + len(names) + unchanged_long + pair + len(short) + len(short_ids) + unchanged_short_id + unchanged_alpha + len(person)
    return {'pair_counts': dict(sens.pair_counts), 'pair_leaks': pair, 'bank': bank, 'control': control, 'exchanges': len(raw.exchanges), 'tokens': sens.counts(),
            'hits_whole': len(whole), 'hits_nums': len(nums), 'hits_names': len(names), 'hits_short': len(short), 'short_tokens': len(sens.short), 'hits_short_ids': len(short_ids), 'short_id_tokens': len(sens.short_ids), 'unchanged_short_id': unchanged_short_id, 'hits_person': len(person), 'person_tokens': len(sens.person),
            'unchanged_alpha_number': unchanged_alpha, 'unchanged_long': unchanged_long, 'unchanged_short_info': unchanged_short, 'misaligned': misaligned,
            'hits': hits, 'problems': ['збіги: %d' % hits] if hits else []}


def positional_values(bank, rec):
    out = {}
    for idx, ex in enumerate(rec.exchanges):
        req = ex['request']
        segs = req['path'].split('/')
        for i in A.path_segments(bank, req['path']):
            out[(idx, ('path', i))] = segs[i]
        for k, _, v in A.query_pairs_raw(req['query']):
            if bank == 'privat' and k in ('acc', 'followId'):
                out[(idx, ('query', k))] = v
        for role, nd, where in A.request_body(bank, ex)[1]:
            if nd.kind != 'lit':
                out[(idx, ('reqbody',) + tuple(where))] = nd.value
        if ex['response']:
            root = jsonspan.parse(R.body_text(ex))
            for role, nd, where in schema.leaves(bank, req['path'], ex['response']['status'], root):
                if nd.kind != 'lit':
                    out[(idx, ('body',) + tuple(where))] = nd.value
    return out


# ======================================================================== (б)
def _body_class(raw_bytes):
    try:
        raw_bytes.decode('utf-8')
        utf8 = True
    except UnicodeDecodeError:
        utf8 = False
    return (raw_bytes[:3] == b'\xef\xbb\xbf', utf8, any(b > 127 for b in raw_bytes))


def check_b(bank, raw_dir, anon_dir, map_path, cfg=None):
    """Перевірка (б): структура запису збережена."""
    rec, b = A.load_bank(bank, raw_dir, map_path, cfg)
    b.build_sweep()
    problems, counts = [], {'exchanges': 0, 'leaves': 0, 'keep_equal': 0, 'replaced_shape': 0, 'free_text_cleaned': 0}

    def bad(msg):
        problems.append(msg)

    try:
        anon = R.Recording.from_dir(anon_dir)
    except R.FormatError:
        bad('знеособлений запис порушує формат FORMAT.md v1')
        return {'bank': bank, 'counts': counts, 'problems': problems}

    if rec.manifest != anon.manifest:
        bad('маніфест відрізняється')
    if len(rec.exchanges) != len(anon.exchanges):
        bad('кількість обмінів')
        return {'bank': bank, 'counts': counts, 'problems': problems}
    for n, (x, y) in enumerate(zip(rec.exchanges, anon.exchanges), 1):
        counts['exchanges'] += 1
        tag = 'обмін %d' % n
        if set(x) != set(y) or list(x) != list(y):
            bad(tag + ': ключі обміну')
        for k in ('format', 'formatVersion', 'seq', 'scenario', 'startedUtc', 'durationMs'):
            if x.get(k) != y.get(k):
                bad('%s: %s' % (tag, k))
        if x['request']['method'] != y['request']['method'] or x['request']['host'] != y['request']['host'] \
                or set(x['request']) != set(y['request']):
            bad(tag + ': метод/хост/ключі запиту')
        _check_request(bank, tag, x['request'], y['request'], bad)
        _check_request_body(bank, tag, x['request'], y['request'], b, counts, bad)
        if (x['response'] is None) != (y['response'] is None):
            bad(tag + ': response/failure')
            continue
        if x['response'] is None:
            if x['failure']['kind'] != y['failure']['kind'] or b.clean_text(x['failure']['text']) != y['failure']['text']:
                bad(tag + ': failure')
            continue
        rx, ry = x['response'], y['response']
        if rx['status'] != ry['status'] or rx['headers'] != ry['headers'] or set(rx) != set(ry):
            bad(tag + ': статус/заголовки')
        bx, by = R.body_bytes(x), R.body_bytes(y)
        if ry['bodyLength'] != len(by) or rx['bodyLength'] != len(bx):
            bad(tag + ': bodyLength')
        if _body_class(bx) != _body_class(by):
            bad(tag + ': кодування тіла')
        _check_body(bank, tag, x, y, b, counts, bad)
    return {'bank': bank, 'counts': counts, 'problems': problems}


def _check_request(bank, tag, rx, ry, bad):
    sx, sy = rx['path'].split('/'), ry['path'].split('/')
    if len(sx) != len(sy):
        bad(tag + ': довжина шляху')
        return
    roles = A.path_segments(bank, rx['path'])
    for i, (a, c) in enumerate(zip(sx, sy)):
        if (shape(a) != shape(c)) if i in roles else (a != c):
            bad('%s: сегмент шляху %d' % (tag, i))
    qx, qy = A.query_pairs_raw(rx['query']), A.query_pairs_raw(ry['query'])
    if [(k, e) for k, e, _ in qx] != [(k, e) for k, e, _ in qy]:
        bad(tag + ': ключі запиту')
        return
    for (k, _, a), (_, _, c) in zip(qx, qy):
        replaced = bank == 'privat' and k in ('acc', 'followId')
        if (shape(a) != shape(c)) if replaced else (a != c):
            bad('%s: параметр запиту %s' % (tag, k))


def _check_request_body(bank, tag, rx, ry, b, counts, bad):
    """ Тіло запиту v2: `port` і `bodyOmitted` ті самі; `bodyBase64` / `bodyMasked` -- структура та сама, KEEP не змінено, замінені мають ту саму форму,
    `bodyLength` відповідає байтам."""
    if rx.get('port') != ry.get('port'):
        bad(tag + ': port')
    if (rx.get('bodyOmitted'), rx.get('bodyOmittedReason')) != (ry.get('bodyOmitted'), ry.get('bodyOmittedReason')):
        bad(tag + ': bodyOmitted')
    if 'bodyMasked' in rx and rx['bodyMasked'].get('fields') != ry.get('bodyMasked', {}).get('fields'):
        bad(tag + ': перелік полів bodyMasked')
    if 'bodyBase64' in ry and ry['bodyLength'] != len(base64.b64decode(ry['bodyBase64'])):
        bad(tag + ': bodyLength запиту')
    if 'bodyBase64' not in rx and 'bodyMasked' not in rx:
        return
    try:
        tx, ty = R.request_body_text({'request': rx}), R.request_body_text({'request': ry})
        nx, ny = jsonspan.parse(tx), jsonspan.parse(ty)
    except (UnicodeDecodeError, TypeError, KeyError, jsonspan.JsonSpanError):
        bad(tag + ': тіло запиту не JSON / не UTF-8 / форма змінилась')
        return
    _check_json(bank, tag + ' (запит)', tx, ty, nx, ny, lambda n: schema.request_leaves(bank, rx['path'], n), b, counts, bad)


def _check_body(bank, tag, x, y, b, counts, bad):
    try:
        tx, ty = R.body_text(x), R.body_text(y)
        nx, ny = jsonspan.parse(tx), jsonspan.parse(ty)
    except UnicodeDecodeError:
        bad(tag + ': тіло не декодується за charset із content-type')
        return
    except jsonspan.JsonSpanError:
        bad(tag + ': тіло не JSON')
        return
    path, status = x['request']['path'], x['response']['status']
    _check_json(bank, tag, tx, ty, nx, ny, lambda n: schema.leaves(bank, path, status, n), b, counts, bad)


def _check_json(bank, tag, tx, ty, nx, ny, leaves_of, b, counts, bad):
    if jsonspan.skeleton(tx, nx) != jsonspan.skeleton(ty, ny):
        bad(tag + ': скелет тіла (ключі, типи, довжини масивів, пробіли)')
        return
    lx = leaves_of(nx)
    ly = leaves_of(ny)
    if len(lx) != len(ly):
        bad(tag + ': кількість скалярів')
        return
    for (role, a, where), (_, c, _) in zip(lx, ly):
        counts['leaves'] += 1
        here = '%s: %s' % (tag, '.'.join(str(w) for w in where))
        if jsonspan.scalar_type(a) != jsonspan.scalar_type(c):
            bad(here + ': тип')
            continue
        if role == 'KEEP':
            key = next((w for w in reversed(where) if isinstance(w, str)), '')
            if a.kind == 'str' and b.clean_text(a.value) != a.value:
                counts['free_text_cleaned'] += 1                       # рядкове поле KEEP зі значенням ролі ID / ACC: очікується зачистка тією ж заміною
                if b.clean_text(a.value) != c.value:
                    bad(here + ': зачищене поле KEEP')
            elif a.value != c.value:
                bad(here + ': KEEP змінено')
            else:
                counts['keep_equal'] += 1
            continue
        if a.kind == 'lit':
            if a.value != c.value:
                bad(here + ': літерал')
            continue
        if role in NAME_ROLES:
            if (a.value.strip() == '') != (c.value.strip() == ''):
                bad(here + ': порожнє/непорожнє')
            else:
                counts['replaced_shape'] += 1
        else:
            if shape(a.value) != shape(c.value):
                bad(here + ': форма')
            else:
                counts['replaced_shape'] += 1


# ======================================================================== (в)
class Mapper:
    """Очікувана заміна за мапою: лише читання. Відсутнє в мапі -> KeyError (це збій перевірки, не нова заміна)."""

    def __init__(self, bank):
        self.b = bank
        self.m = bank.fakes.m

    def acc(self, raw):
        if raw == '':
            return raw
        m14 = self.m.get('acc14', {})
        if raw in m14:
            return m14[raw]
        v = raw.strip()
        if re.fullmatch(r'UA\d{27}', v):
            core = v[10:]
            st = core.lstrip('0')
            new = self.m['core'][st].rjust(len(core), '0') if st else core
            bban = v[4:10] + new
            return 'UA' + gen.iban_check_digits('UA', bban) + bban
        if re.fullmatch(r'\d+', v):
            st = v.lstrip('0')
            return v if not st else '0' * (len(v) - len(st)) + self.m['core'][st]
        return self.m['scramble'][v]

    def ident(self, raw):
        return raw if raw == '' else self.m['ident'][raw]

    def code(self, raw):
        if raw.strip() == '':
            return raw
        v = raw.strip()
        return self.m['code'][v] if v in self.m['code'] else self.m['scramble'][v]

    def name(self, raw):
        if raw.strip() == '':
            return raw
        lead = raw[:len(raw) - len(raw.lstrip())]
        trail = raw[len(raw.rstrip()):]
        return lead + self.m['text']['name:' + ws(raw.strip())] + trail

    def text(self, raw):
        return self.b.clean_text(raw)


_PURPOSE_TAIL = re.compile(r'((?: Сума комісії \S+)?(?: Кешбек \S+)?)$')


def purpose_shape(s):
    """Форма призначення: непорожнє?, хвіст «Сума комісії / Кешбек» (з KEEP-чисел), маркер платника юросіб, нове поле
    складання (переніс рядка між description і comment)."""
    return (s.strip() != '', _PURPOSE_TAIL.search(s).group(1), ' Фактичний платник:' in s, '\n' in s.strip())


class Diff:
    def __init__(self, bank_name, mapper):
        self.bank = bank_name
        self.mp = mapper
        self.problems = []
        self.compared = 0
        self.replaced = 0

    def rules(self):
        mp = self.mp
        r = {'НомерСчета': mp.acc, 'КонтрагентНомерСчета': mp.acc, 'КонтрагентКод': mp.code,
             'КонтрагентНаименование': mp.name, 'ИдентификаторОперации': mp.ident, 'Ид': mp.ident}
        if self.bank == 'privat':
            r['НомерДокумента'] = mp.text                                            # Привата: NUM_DOC (KEEP) зачищається від значень ролей ID / ACC (тією ж заміною з мапи)
        elif self.bank == 'pumb':                                                    # number: суто цифровий -- KEEP (той самий), з літерою -- роль ID (`schema.DOC_NUMBER_FIELDS`)
            r['НомерДокумента'] = lambda v: mp.ident(v) if any(c.isalpha() for c in v) else v
        else:
            r['НомерДокумента'] = mp.ident
        return r

    def cmp(self, a, b, path):
        if isinstance(a, dict):
            if not isinstance(b, dict) or list(a) != list(b):
                self.problems.append(path + ': ключі')
                return
            for k in a:
                self.field(k, a[k], b[k], path + '.' + k)
        elif isinstance(a, list):
            if not isinstance(b, list) or len(a) != len(b):
                self.problems.append(path + ': довжина')
                return
            for i, (x, y) in enumerate(zip(a, b)):
                self.cmp(x, y, '%s[%d]' % (path, i))
        else:
            self.compared += 1
            if a != b:
                self.problems.append(path)

    def field(self, k, a, b, path):
        rules = self.rules()
        if k == 'НазначениеПлатежа':
            self.compared += 1
            self.replaced += 1
            if purpose_shape(a) != purpose_shape(b):
                self.problems.append(path + ': форма призначення')
            return
        if k in ('ОписаниеБанка', 'text') and isinstance(a, str):
            self.compared += 1
            if self.mp.text(a) != b:
                self.problems.append(path)
            return
        if k in rules and isinstance(a, str):
            self.compared += 1
            self.replaced += 1
            try:
                want = rules[k](a)
            except KeyError:
                self.problems.append(path + ': немає в мапі')
                return
            if want != b:
                self.problems.append(path + ': не дорівнює значенню з мапи')
            return
        if k == 'ОтступыПрименены':
            self.compared += 1
            if sorted(set(a) - {'dev5'}) != sorted(set(b) - {'dev5'}):
                self.problems.append(path)
            return
        if k == 'Запросы':
            return                                   # окремо
        self.cmp(a, b, path)


def _outcome(reading, label):
    """-> ('ok', словник еталона) | ('exc', ім'я виняткy)."""
    try:
        d, exp, old = etalon.build_from(reading.recording(), dataclasses.replace(reading.params, strict_first_request=False), sid=reading.id, title=label, focus=[], macro=reading.name,
                                        synthetic=False)
        return 'ok', d
    except Exception as e:                                  # noqa: BLE001 -- порівнюється вид винятку, не текст
        return 'exc', type(e).__name__


def check_c(bank, raw_dir, anon_dir, map_path, cfg=None):
    """Перевірка (в): оракул на сирому й знеособленому читанні."""
    rec, b = A.load_bank(bank, raw_dir, map_path, cfg)
    b.build_sweep()
    anon = R.Recording.from_dir(anon_dir)
    mp = Mapper(b)
    rr, ra = RD.readings(rec), RD.readings(anon)
    problems = []
    res = {'bank': bank, 'readings': len(rr), 'compared_ok': 0, 'both_exception': 0, 'fields_compared': 0, 'fields_replaced': 0,
           'requests_compared': 0}
    if [r.id for r in rr] != [r.id for r in ra]:
        problems.append('перелік читань')
        res['problems'] = problems
        return res
    for r1, r2 in zip(rr, ra):
        tag = r1.id
        k1, o1 = _outcome(r1, tag)
        k2, o2 = _outcome(r2, tag)
        if k1 != k2 or (k1 == 'exc' and o1 != o2):
            problems.append('%s: результат оракула (%s / %s)' % (tag, k1, k2))
            continue
        if k1 == 'exc':
            res['both_exception'] += 1
            continue
        try:
            want_account = mp.acc(r1.params.account)
        except KeyError:
            want_account = None
        if want_account != r2.params.account:
            problems.append(tag + ': рахунок параметрів')
        d = Diff(bank, mp)
        d.cmp(o1['expected'], o2['expected'], tag + '.expected')
        d.cmp(o1['oldProcessing'], o2['oldProcessing'], tag + '.oldProcessing')
        d.cmp(o1['dependsOn'], o2['dependsOn'], tag + '.dependsOn')
        d.cmp({k: v for k, v in o1['parameters'].items() if k != 'НомерСчета'},
              {k: v for k, v in o2['parameters'].items() if k != 'НомерСчета'}, tag + '.parameters')
        want_req = []                    # лише спожиті оракулом запити (I1): беремо їх з еталона сирого читання
        if bank == 'pumb':               # ПУМБ: запити з портом і ТІЛОМ -- через ту саму заміну, що знеособлення; спожиті -- префікс обмінів читання
            want_req = [expected.request_entry({'request': b.request(e['request'])}, bank) for e in r1.exchanges[:len(o1['expected']['Запросы'])]]
        for rq in ([] if bank == 'pumb' else o1['expected']['Запросы']):
            q = b.request({'method': rq['Метод'], 'host': rq['Хост'], 'path': rq['Путь'],
                           'query': '&'.join('%s=%s' % (k, v) for k, v in rq['Запрос'])})
            want_req.append({'Метод': q['method'], 'Хост': q['host'], 'Путь': q['path'],
                             'Запрос': [list(kv) for kv in urllib.parse.parse_qsl(q['query'], keep_blank_values=True)]})
        got_req = o2['expected']['Запросы']
        if want_req != got_req:
            problems.append(tag + ': запити')
        res['requests_compared'] += len(want_req)
        problems += d.problems
        res['compared_ok'] += 1
        res['fields_compared'] += d.compared
        res['fields_replaced'] += d.replaced
    res['problems'] = problems
    return res


# ======================================================================== випуск еталонів
def write_etalons(bank, anon_dir, out_root, label='run1'):
    """Читання знеособленого запису + еталони (оракулом). -> (записано, пропущено з причиною)."""
    anon = R.Recording.from_dir(anon_dir)
    written, skipped = 0, []
    for r in RD.readings(anon):
        try:
            d, _, _ = etalon.build_from(r.recording(), r.params, sid=r.id, title='знеособлений запис %s: %s' % (label, r.scenario), focus=[],
                                        macro=r.name, synthetic=False)
        except Exception as e:                              # noqa: BLE001
            skipped.append((r.id, type(e).__name__ + (': ' + str(e) if isinstance(e, expected.RecordingMismatch) else '')))      # текст RecordingMismatch -- фіксований, без значень
            continue
        rec_dir = os.path.join(out_root, 'readings', bank, r.id)
        r.recording().to_dir(rec_dir)
        path = os.path.join(out_root, 'etalons', r.etalon_name + '.json')
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write(etalon.dumps(d))
        written += 1
    return written, skipped
