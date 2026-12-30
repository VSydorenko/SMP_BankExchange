// Модуль-вход дополнения Munin (расширение SMP_MuninMCP находит его по суффиксу _MuninMCP): инструмент агента
// bank_statement_load и тема help. Здесь только вход контракта, разбор параметров и преобразование результата; чтение,
// распознавание и запись выписки - в СМП_ВыпискиБанков (ADR-0028). К модулям Munin обращение только через Контекст.Ядро.

#Область ПрограммныйИнтерфейс

// Описание дополнения. Константа: не читает базу и не зависит от пользователя и сеанса - его строят и канал пользователя,
// и канал управления, и версия манифеста у них должна совпадать.
//
// Параметры:
//  Контекст - Структура - фасад ядра Munin (Ядро).
//
// Возвращаемое значение:
//  Структура - Префикс, Инструменты, Темы.
Функция ОписаниеДополнения(Контекст) Экспорт

	// dryRun, snapshot и свойство режима skipClosingDates в схему входа добавляет ядро: объявленное здесь имя ядра исключило бы
	// все дополнение.
	Инструменты = Новый Массив;
	Инструменты.Добавить(Контекст.Ядро.ОписаниеИнструмента(
		"statement_load",
		"Load a bank statement through the bank API",
		ОписаниеЗагрузки(),
		СхемаВхода(),
		СхемаВыхода(),
		60000,
		Истина,
		СтрРазделить("skipClosingDates", ","),
		СтрРазделить("bankAccount,from,to", ",")));

	Темы = Новый Массив;
	Темы.Добавить(Новый Структура("id, title, keywords, body",
		"bank-statement-load",
		"Bank statement loading: workflow, statuses, templates and retries",
		СловаТемы(),
		ТекстТемы()));

	Возврат Новый Структура("Префикс, Инструменты, Темы", "bank", Инструменты, Темы);

КонецФункции

#КонецОбласти

#Область СлужебныеПроцедурыИФункции

Функция ОписаниеЗагрузки()

	Возврат "Loads the statement of an organization bank account into the database through the bank API: reads the bank, "
		+ "recognizes every operation and creates and posts bank documents (Документ.ПоступлениеНаСчет for incoming, "
		+ "Документ.РасходСоСчета for outgoing). An operation that cannot be resolved becomes an unposted document with the "
		+ "reason in its Комментарий (comment). Documents already loaded are not changed, so repeating a call is safe. "
		+ "Parameters: `bankAccount` is the reference string of the bank account (catalog Справочник.БанковскиеСчета, find "
		+ "it with object_find); `from` and `to` are the first and the last day of the period, YYYY-MM-DD, Kyiv dates, `to` "
		+ "not before `from` and not after today; `limit` (1-100, default 50) caps the rows in `items`. "
		+ "Call it with `dryRun` true first: the bank is read, nothing is written and the response has `snapshot.id`. Then "
		+ "call it with `snapshot` set to that id instead of `bankAccount`, `from` and `to` to write exactly the data that "
		+ "was read. The dry run does not check posting. "
		+ "Result: `summary` (counts), `items` (only the rows that need attention) and `truncated` (true when not all of "
		+ "them fit). The bank account needs an API connection configured in the database; loading from a file is not "
		+ "supported. "
		+ "Do NOT use it to change a loaded document (use object_edit), to repost documents (use documents_repost) or to "
		+ "look up documents (use query_run). Read the help topic bank-statement-load before the first use. "
		+ "Example arguments: {""bankAccount"": ""<reference from object_find>"", ""from"": ""2026-12-01"", ""to"": "
		+ """2026-12-15"", ""dryRun"": true}, then {""snapshot"": ""<snapshot.id>""}.";

КонецФункции

// Ни один параметр не обязателен: вызов со снимком источника не несет bankAccount, from и to, и проверяет их сам инструмент.
// Форматы шлюз не проверяет, format - только подсказка агенту.
Функция СхемаВхода()

	Счет = Новый Структура("type, description", "string",
		"Reference string <type>:<UUID> of the organization bank account (catalog Справочник.БанковскиеСчета), as returned "
		+ "by object_find. Do not pass it together with snapshot.");
	Начало = Новый Структура("type, format, description", "string", "date",
		"First day of the period, YYYY-MM-DD, Kyiv date. Do not pass it together with snapshot.");
	Конец = Новый Структура("type, format, description", "string", "date",
		"Last day of the period, inclusive, YYYY-MM-DD, Kyiv date: not before from and not after today. "
		+ "Do not pass it together with snapshot.");
	Лимит = Новый Структура("type, minimum, maximum, default, description", "integer", 1, 100, 50,
		"Maximum number of rows returned in items (default 50). It does not limit what is loaded.");

	Возврат Новый Структура("type, properties, additionalProperties", "object",
		Новый Структура("bankAccount, from, to, limit", Счет, Начало, Конец, Лимит), Ложь);

КонецФункции

// Одна схема на пробу и запись: статусы и счетчики - объединение обоих режимов, обязательно только то, что есть в обоих.
// Корень и вложенные объекты открыты: ядро добавляет в корень dryRun, snapshot и notes, а расхождение ответа со схемой
// после записи дало бы агенту ошибку вместо результата.
Функция СхемаВыхода()

	ТипСтрока = Новый Структура("type", "string");
	ТипЦелое = Новый Структура("type", "integer");

	Период = Новый Структура("type, properties, required", "object",
		Новый Структура("from, to", ТипСтрока, ТипСтрока),
		СтрРазделить("from,to", ","));

	Счетчики = Новый Структура("type, properties, required", "object",
		Новый Структура("operations, new, newWithErrors, created, createdUnposted, alreadyLoaded, error",
			ТипЦелое, ТипЦелое, ТипЦелое, ТипЦелое, ТипЦелое, ТипЦелое, ТипЦелое),
		СтрРазделить("operations", ","));

	Замечание = Новый Структура("type, properties, required", "object",
		Новый Структура("field, level, text", ТипСтрока,
			Новый Структура("type, enum", "string", СтрРазделить("error,warning", ",")), ТипСтрока),
		СтрРазделить("field,level,text", ","));

	Статус = Новый Структура("type, enum", "string",
		СтрРазделить("new,newWithErrors,alreadyLoaded,created,createdUnposted,error", ","));

	// Пустых значений в данных нет, поэтому дата, сумма и документ не обязательны (в пробе документа нет).
	СтрокаОтвета = Новый Структура("type, properties, required", "object",
		Новый Структура("index, date, direction, amount, status, document, remarks", ТипЦелое, ТипСтрока, ТипСтрока,
			Новый Структура("type", "number"), Статус, ТипСтрока, Новый Структура("type, items", "array", Замечание)),
		СтрРазделить("index,status", ","));

	Свойства = Новый Структура("bankAccount, period, summary, items, truncated", ТипСтрока, Период, Счетчики,
		Новый Структура("type, items", "array", СтрокаОтвета), Новый Структура("type", "boolean"));

	Возврат Новый Структура("type, properties, required", "object", Свойства,
		СтрРазделить("bankAccount,period,summary,items,truncated", ","));

КонецФункции

Функция СловаТемы()

	Слова = Новый Массив;
	Слова.Добавить("bank statement");
	Слова.Добавить("client bank");
	Слова.Добавить("payment");
	Слова.Добавить("payment purpose");
	Слова.Добавить("cash flow item");
	Слова.Добавить("counterparty");
	Слова.Добавить("unposted document");
	Слова.Добавить("retry");
	Слова.Добавить("выписка банка");
	Слова.Добавить("виписка банку");

	Возврат Слова;

КонецФункции

// Строки соединяются LF: переносы из исходника в тексте темы не нужны, а символ CR ядро не пропускает.
Функция ТекстТемы()

	Строки = Новый Массив;

	Строки.Добавить("Workflow of bank_statement_load");
	Строки.Добавить("1. Find the bank account with object_find (catalog Справочник.БанковскиеСчета).");
	Строки.Добавить("2. Make a dry run with bankAccount, from, to and dryRun true. The bank is read once and the response has "
		+ "snapshot.id. Nothing is written and posting is not checked.");
	Строки.Добавить("3. Review summary and items. Add missing payment purpose templates or default cash flow items.");
	Строки.Добавить("4. Write with snapshot set to snapshot.id instead of bankAccount, from and to: exactly the data read "
		+ "by the dry run is written. When the settings require confirmation, a write without snapshot is rejected "
		+ "(dryRunRequired); otherwise you may also write directly with bankAccount, from and to. If the snapshot has "
		+ "expired (snapshotNotFound), make a new dry run.");
	Строки.Добавить("snapshot.incompleteReason says that some rows of the bank response were rejected and will get no "
		+ "document: report them to the user.");
	Строки.Добавить("");
	Строки.Добавить("Payment purpose templates");
	Строки.Добавить("They are the catalog Справочник.СоответствияНазначенийПлатежаИРеквизитовПлатежа. A template matches when "
		+ "its ФразаДляПоискаВНазначенииПлатежа is a substring of the payment purpose, letter case ignored; an empty "
		+ "phrase matches nothing. Templates are checked in the order of their codes and the first matching one wins. A "
		+ "template applies to incoming rows only if ВидОперацииПоступленияНаСчет is filled and to outgoing rows only if "
		+ "ВидОперацииРасходаСоСчета is filled; templates marked for deletion are ignored. Templates are used only for "
		+ "rows whose operation kind is not already known (a loaded document, a transfer between own accounts, an "
		+ "employee, a prepared payment order). A new template works at the next recognition, including the write that "
		+ "follows a dry run.");
	Строки.Добавить("");
	Строки.Добавить("Default cash flow item");
	Строки.Добавить("It is the attribute СтатьяДДСПоУмолчанию of the contract (Справочник.ДоговорыКонтрагентов), used when "
		+ "the counterparty keeps settlements by contracts (ВестиРасчетыПоДоговорам) and the contract is known, and of "
		+ "the counterparty (Справочник.Контрагенты). Order of precedence: a payment order or a template, then the "
		+ "contract, then the counterparty, then the default of the operation kind. Set it with object_edit.");
	Строки.Добавить("");
	Строки.Добавить("Statuses and result");
	Строки.Добавить("Dry run: new (a document will be created, no error remarks), newWithErrors (there are error remarks: "
		+ "the document will be created unposted or not created), alreadyLoaded.");
	Строки.Добавить("Write: created, createdUnposted, alreadyLoaded, error (the document is not written).");
	Строки.Добавить("summary counts the rows by status; the counts add up to operations. items holds only the rows that need "
		+ "attention: newWithErrors, createdUnposted, error, rows with warnings and alreadyLoaded rows whose document is "
		+ "not posted. index is the number of the operation in the statement. truncated true means that not all of them "
		+ "fit: find the rest with query_run by bank account and period.");
	Строки.Добавить("A remark has field (the column it is about, or document for a failure of writing or posting), level "
		+ "(error or warning) and text in the language of the session. The reason of a disputed document is also kept in "
		+ "its Комментарий.");
	Строки.Добавить("To fix an unposted document, correct its data with object_edit and then post it with documents_repost. "
		+ "Running the load again does not change a loaded document.");
	Строки.Добавить("");
	Строки.Добавить("Retries");
	Строки.Добавить("Repeating a load is safe: a loaded operation is recognized and is not created twice (alreadyLoaded).");
	Строки.Добавить("After running, poll operation_status; repeat the call only if the operation ended without a result.");
	Строки.Добавить("Repeat after a cancellation or an INTERNAL error: a part may have been written. accountBusy (a scheduled "
		+ "exchange or a form is working with the account) and bankRetryLater (bank rate limit or temporary failure): "
		+ "repeat later. bankActionRequired needs a person (credentials or bank settings) or a shorter period.");
	Строки.Добавить("A cancellation can leave a document unposted without any reason in Комментарий: the next load shows it "
		+ "in items. Never repost in bulk by period: some unposted documents are disputed and would be posted with "
		+ "incomplete data. Repost without review only a document whose Комментарий is empty; fix the others first.");
	Строки.Добавить("");
	Строки.Добавить("Counterparties");
	Строки.Добавить("The counterparty of an operation is found only by its ЄДРПОУ or РНОКПП code, never by name or bank "
		+ "account (transfers between own accounts, employees, bank fees and counterparties taken from a payment order or "
		+ "from a document found by its number are resolved otherwise). If several counterparties have the same code, "
		+ "none is chosen: remove the duplicate. A code absent from the database creates a new counterparty.");

	Возврат СтрСоединить(Строки, Символы.ПС);

КонецФункции

#КонецОбласти
