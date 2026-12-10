# -*- coding: utf-8 -*-
"""Читання DBF контейнером продукту (sslib.util.read_dbf).

Дані синтетичні, вигадані тут. Файл містить NUL посеред поля, NUL у кінці поля після ведучого пробілу й
вилучений запис посередині: результат відомий наперед.

Запуск (з теки tools/statement-samples):  python -P -m unittest discover -s tests
"""
import os
import struct
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from sslib.util import read_dbf


def build_dbf(fields, records):
    """Збирає dBase III вручну. fields: [(ім'я, довжина)] (усі типу C); records: [(вилучений?, [байти поля...])]."""
    hlen = 32 + 32 * len(fields) + 1
    rlen = 1 + sum(ln for _, ln in fields)
    out = bytearray(b'\x03\x7c\x0a\x0e')
    out += struct.pack('<IHH', len(records), hlen, rlen)
    out += b'\x00' * 20
    for name, ln in fields:
        out += name.encode('ascii').ljust(11, b'\x00') + b'C' + b'\x00' * 4 + bytes([ln % 256, ln // 256]) + b'\x00' * 14
    out += b'\x0d'
    for deleted, values in records:
        out += b'*' if deleted else b' '
        for (_, ln), v in zip(fields, values):
            out += v.ljust(ln, b' ')
    out += b'\x1a'
    return bytes(out)


FIELDS = [('A', 10), ('B', 6)]
# 1: NUL посеред поля A; 2: вилучений; 3: ведучий пробіл, NUL у кінці перед добивкою.
DATA = build_dbf(FIELDS, [
    (False, [b'ab\x00cd', b'one']),
    (True, [b'zz', b'two']),
    (False, [b' x\x00', b'  y']),
])


class ProductDbfModel(unittest.TestCase):
    def test_nul_to_apostrophe_physical_numbers(self):
        fields, recs, meta = read_dbf(DATA, enc='cp1251')
        self.assertEqual(recs, [{'A': "ab'cd", 'B': 'one'}, {'A': " x'", 'B': '  y'}])
        self.assertEqual(meta['numbers'], [1, 3])          # вилучений другий запис номер займає
        self.assertEqual(meta['deleted'], 1)

    def test_keeps_leading_and_strips_only_trailing_spaces(self):
        data = build_dbf([('A', 8)], [(False, [b'  ab  '])])
        _, recs, _ = read_dbf(data, enc='cp1251')
        self.assertEqual(recs, [{'A': '  ab'}])


if __name__ == '__main__':
    unittest.main()
