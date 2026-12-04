# SMP_BankExchange — інструкції проєкту

Обмін з клієнт-банком для конфігурацій 1С / BAS: три розширення й зовнішні обробки читання
виписок. Процес і контур сховищ — плагін `v8storagekit` (профіль `.agents/kit.profile.json`).

## Продукти

| Воркспейс | Що це | Ім'я розширення в 1С | Сховище |
|---|---|---|---|
| `SMP_BankExchange_SMB` | BAS small business — **УНФ, українська** | `SMP_BankExchange_SMB` | `СМП_BankExchange_SMB` |
| `SMP_BankExchange_SMBru` | **УНФ, російська** | `SMP_BankExchange_SMBru` | `СМП_BankExchange_SMBru` |
| `SMP_BankExchange_ACC` | BAS for accounting — українська бухгалтерія | `SMP_BankExchange_ACC` | `СМП_BankExchange_BP` |
| `epf` | обробки читання форматів виписок (`truth: git`) | — | — |

Дві історичні пастки в іменах:
- тека сховища ACC — **`_BP`**, а розширення — **`_ACC`**: ключ джерела береться з імені розширення,
  шлях — зі `storagePath`;
- до тега `legacy/gitsync-2025-02` тека `SMB` означала *російську* УНФ, а `BAS small business` —
  *українську*. Історія до межі — `docs/history-gitsync.md`.

## Де що

| Що | Де |
|---|---|
| Архітектура, контракт обробки, банки | `docs/architecture/`, `docs/banks/` |
| Терміни й рішення | `docs/GLOSSARY.md`, `docs/adr/` |
| Спеки й плани платформи SMB | `docs/superpowers/specs/`, `docs/superpowers/plans/` |
| Статус робіт | лише GitHub: віхи й issues (скіл `v8storagekit:track`) |
| Базові лінії інструментів — що вважати нормою у виводі | `docs/known-state.md` |
| Чужі матеріали дослідження (специфікації API, експорти чатів) | `temp/` (гітігноровано) |

## Межі

- **Репозиторій публічний.** Секрети, паролі баз і локальні шляхи — лише в гітігнорованих
  `v8storagekit.local.yaml` і `v8project.local.yaml`. Шлях сховища в маніфесті — свідомий виняток.
- У `docs/` — лише висновки своїми словами. Чужі специфікації й експорти чатів (там імена реальних
  людей) — лише в `temp/`. Реальні дані файлів власника — лише в `temp/` і `.agents/out/`; у git —
  лише кількості.
- Жодних `ConfigurationRepositoryCommit`/`Lock`/`UnlockObjects`; файли ліцензій 1С не чіпати.

## База агента SMB — спільна серверна

База агента воркспейсу `SMP_BankExchange_SMB` серверна й спільна (накладка `v8project.local.yaml`).
Тому на ній руйнівні `kit provision` і `push` без `sourceSet`. Збірка й прогін тестів —
`docs/known-state.md`, розділ «База агента SMB».

Тести YaXUnit: тестове розширення — source-set `SMP_BankExchange_SMB_Tests` (`tests/src`), продукт —
`SMP_BankExchange_SMB`, платформа runtime — `8.3.27`.

## Уніка — специфіка проєкту

- Запозичення (`object.borrow`) і `unica.diff` потребують вивантаженої `cf/src`
  (`v8storagekit:infobase-dump`). Без неї розширення в базу агента не стане: більшість його
  об'єктів запозичені.
- **`.cfe`** — з бази агента: `push` з явним `sourceSet`, потім `unica.run` `download` зі
  `state: working`; `output` — у `build/artifacts/` воркспейсу (шлях відносний до воркспейсу).
  **`.epf`/`.erf`** — `make`. Свіжість артефакту перевіряти за датою файлу: `build/artifacts/` між
  прогонами не чиститься.
- **`.cf`** людина в сховищі застосовує через «Порівняти, об'єднати з конфігурацією з файлу», а не
  завантаженням цілком.
