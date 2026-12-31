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

// Чтение источника: параметры агента -> данные снимка. Базу не пишет: транзакции ядра здесь нет, и запись осталась бы.
// Порядок проверок значим: без права чтения запрос видимости счета бросил бы исключение, а без права на регистр
// блокировка неотличима от занятой. Попытки нет: исключение ядро отдает агенту без текста.
//
// Параметры:
//  Имя - Строка - имя инструмента; инструмент с источником один.
//  Параметры - Структура, Соответствие - аргументы агента: bankAccount, from, to, limit.
//  Контекст - Структура - фасад ядра Munin (Ядро).
//
// Возвращаемое значение:
//  Структура - Контекст.Ядро.Источник или Контекст.Ядро.Ошибка.
Функция ПрочитатьИсточник(Имя, Параметры, Контекст) Экспорт

	Ядро = Контекст.Ядро;

	// С профилем безопасности функция возвращает строку, а не булево.
	Если БезопасныйРежим() <> Ложь Тогда
		Возврат Ядро.Ошибка("UNSUPPORTED",
			"The extension of this tool runs in safe mode: the bank API is not available to it",
			"Ask the administrator to clear the safe mode flag of the bank exchange extension");
	КонецЕсли;

	Запрошено = Новый Структура("БанковскийСчет, УчетнаяЗапись, Начало, Конец");
	Ошибка = РазобратьПараметры(Параметры, Ядро, Запрошено);
	Если Ошибка <> Неопределено Тогда
		Возврат Ошибка;
	КонецЕсли;

	Если Не ЕстьПраваЧтения() Тогда
		Возврат Ядро.Ошибка("ACCESS_DENIED",
			"The user has no rights to load the statement of a bank account",
			"Ask the administrator for access to bank accounts and to the bank exchange");
	КонецЕсли;
	Если Не СчетВиден(Запрошено.БанковскийСчет) Тогда
		Возврат ОшибкаПараметра(Ядро, "bankAccount",
			"The bank account is not found or is not accessible to the user",
			"Find the bank account with object_find");
	КонецЕсли;

	Источник = Справочники.СМП_УчетныеЗаписиБанков.ИсточникЧтенияСчета(Запрошено.БанковскийСчет);
	Если Источник.Вид = "Файл" Тогда
		Возврат Ядро.Ошибка("UNSUPPORTED",
			"The statement of this account is loaded from a file; passing a file to the agent is not available yet",
			"Ask the user to load the file in the bank exchange form or to set up the bank API for this account");
	КонецЕсли;
	// Текст отказа источника называет учетные записи базы и написан для человека у формы.
	Если Источник.Вид <> "Коннектор" Тогда
		Возврат Ядро.Ошибка("PARAM_INVALID",
			"The bank connection settings of this account do not allow reading through the bank API",
			"Ask the user to check the bank exchange records of this account: exactly one, for a supported bank");
	КонецЕсли;

	// Блокировка обмена общая с регламентом и формой: два чтения одной записи вместе исчерпывают лимит запросов банка.
	// Без идентификатора формы - снимается с концом фонового задания.
	Если Не СМП_РегламентВыписок.ЗаблокироватьУчетнуюЗапись(Источник.УчетнаяЗапись) Тогда
		Возврат Ядро.Ошибка("LIMIT_EXCEEDED",
			"The bank account is busy: a scheduled exchange or a form is working with it",
			"Repeat the call later",
			Новый Структура("reason", "accountBusy"));
	КонецЕсли;
	Запрошено.УчетнаяЗапись = Источник.УчетнаяЗапись;

	Ядро.Прогресс(Контекст, 0, 4, "Reading the bank statement");
	РезультатЧтения = СМП_ВыпискиБанков.ПрочитатьAPI(Запрошено.УчетнаяЗапись, Запрошено.Начало, Запрошено.Конец);

	Возврат ИсточникИзЧтения(РезультатЧтения, Запрошено, Ядро);

КонецФункции

// Разбор результата чтения: отказ -> ошибка, принятый конверт -> данные снимка. Отдельно от ПрочитатьИсточник, чтобы
// проверять на чтении с транспортом воспроизведения. Ни один отказ не становится снимком: пустой снимок записал бы
// "0 операций" без ошибки. Тексты банка и коннектора в ошибки не идут: в них бывают адреса и тексты чужого API.
//
// Параметры:
//  РезультатЧтения - Структура - см. СМП_ВыпискиБанков.ПрочитатьAPI.
//  Запрошено - Структура - что читали: БанковскийСчет, УчетнаяЗапись, Начало, Конец.
//  Ядро - ОбщийМодуль - функции ядра Munin (Источник, Ошибка).
//
// Возвращаемое значение:
//  Структура - Ядро.Источник или Ядро.Ошибка.
Функция ИсточникИзЧтения(РезультатЧтения, Запрошено, Ядро) Экспорт

	// Первым: при отказе до чтения в результате нет ни класса отказа, ни банковского счета.
	Если Не ПустаяСтрока(РезультатЧтения.ТекстОтказа) Тогда
		Возврат Ядро.Ошибка("PARAM_INVALID",
			"The statement cannot be requested with the current settings of this bank account",
			"Ask the user to check the bank account and its bank exchange settings");
	КонецЕсли;

	// Класс раньше признака Принята: конверт с отказом банка бывает и принят, и отклонен.
	Выписка = РезультатЧтения.Выписка;
	Если Выписка.КлассОтказа = СМП_ВыпискаБанка.КлассОтказаПовторить() Тогда
		Возврат Ядро.Ошибка("LIMIT_EXCEEDED",
			"The bank did not return the statement: a temporary failure or a request limit",
			"Repeat the call later",
			Новый Структура("reason", "bankRetryLater"));
	КонецЕсли;
	Если Выписка.КлассОтказа <> СМП_ВыпискаБанка.КлассОтказаНет() Тогда
		Возврат Ядро.Ошибка("ACCESS_DENIED",
			"The bank did not return the statement: a person has to act on the bank connection",
			"Ask the user to check the bank credentials and settings; for a long period, try a shorter one",
			Новый Структура("reason", "bankActionRequired"));
	КонецЕсли;
	Если Не РезультатЧтения.Принята Тогда
		Возврат Ядро.Ошибка("INTERNAL",
			"The data of the bank connector does not match the statement contract and was rejected",
			"Tell the user that the bank connection needs checking");
	КонецЕсли;
	// Чтение берет счет из учетной записи заново: между проверкой и чтением запись могли переподключить.
	Если РезультатЧтения.БанковскийСчет <> Запрошено.БанковскийСчет Тогда
		Возврат Ядро.Ошибка("PARAM_INVALID",
			"The bank connection now belongs to another bank account",
			"Read the statement again: make a new dry run");
	КонецЕсли;

	// Исходные данные банка распознаванию и записи не нужны. Колонку удаляем из копии таблицы: копия структуры делит
	// таблицу с оригиналом, а конверт результата чтения не наш.
	КопияВыписки = Новый Структура;
	Для Каждого Поле Из Выписка Цикл
		КопияВыписки.Вставить(Поле.Ключ, Поле.Значение);
	КонецЦикла;
	Операции = Выписка.Операции.Скопировать();
	Операции.Колонки.Удалить("СырыеДанные");
	КопияВыписки.Операции = Операции;

	Данные = Новый Структура("Версия, БанковскийСчет, УчетнаяЗапись, Начало, Конец, Выписка",
		ВерсияДанныхСнимка(),
		РезультатЧтения.БанковскийСчет,
		Запрошено.УчетнаяЗапись,
		НачалоДня(Запрошено.Начало),
		КонецДня(Запрошено.Конец),
		КопияВыписки);

	Возврат Ядро.Источник(Данные, ПричинаНеполноты(РезультатЧтения.НевалидныеСтроки));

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
	Слова.Добавить("bank");
	Слова.Добавить("statement");
	Слова.Добавить("payment");
	Слова.Добавить("purpose");
	Слова.Добавить("template");
	Слова.Добавить("cashflow");
	Слова.Добавить("counterparty");
	Слова.Добавить("unposted");
	Слова.Добавить("repost");
	Слова.Добавить("retry");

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
		+ "account (transfers between own accounts or between your organizations, employees, bank fees and counterparties taken from a payment order or "
		+ "from a document found by its number are resolved otherwise). If several counterparties have the same code, "
		+ "none is chosen: remove the duplicate. A code absent from the database creates a new counterparty.");

	Возврат СтрСоединить(Строки, Символы.ПС);

КонецФункции

// Версия формы данных снимка: меняется вместе с составом полей.
Функция ВерсияДанныхСнимка()

	Возврат 1;

КонецФункции

// Заполняет в Запрошено счет и период из параметров агента: вход недоверенный, и форматы шлюз не проверяет.
// Возвращает ошибку ядра или Неопределено.
Функция РазобратьПараметры(Параметры, Ядро, Запрошено)

	Запрошено.БанковскийСчет = СчетИзСтроки(ЗначениеПараметра(Параметры, "bankAccount"), Ядро);
	Если Запрошено.БанковскийСчет = Неопределено Тогда
		Возврат ОшибкаПараметра(Ядро, "bankAccount",
			"bankAccount is not a reference string of a bank account",
			"Pass the reference string returned by object_find for the catalog Справочник.БанковскиеСчета");
	КонецЕсли;

	Запрошено.Начало = ДеньИзСтроки(ЗначениеПараметра(Параметры, "from"));
	Если Запрошено.Начало = Неопределено Тогда
		Возврат ОшибкаПараметра(Ядро, "from", "from is not a date", "Pass the first day of the period as YYYY-MM-DD");
	КонецЕсли;
	Запрошено.Конец = ДеньИзСтроки(ЗначениеПараметра(Параметры, "to"));
	Если Запрошено.Конец = Неопределено Тогда
		Возврат ОшибкаПараметра(Ядро, "to", "to is not a date", "Pass the last day of the period as YYYY-MM-DD");
	КонецЕсли;
	Если Запрошено.Конец < Запрошено.Начало Тогда
		Возврат ОшибкаПараметра(Ядро, "to", "to is earlier than from", "Pass a period where to is not before from");
	КонецЕсли;
	Сегодня = НачалоДня(СМП_КоннекторыБанковОбщее.МоментUnixВКиевскоеВремя(ТекущаяУниверсальнаяДата() - Дата(1970, 1, 1)));
	Если Запрошено.Конец > Сегодня Тогда
		Возврат ОшибкаПараметра(Ядро, "to", "to is later than today (Kyiv date)", "Pass a period that ends not after today");
	КонецЕсли;

	Возврат Неопределено;

КонецФункции

Функция ЗначениеПараметра(Параметры, Имя)

	Если ТипЗнч(Параметры) = Тип("Соответствие") Тогда
		Возврат Параметры.Получить(Имя);
	КонецЕсли;
	Значение = Неопределено;
	Параметры.Свойство(Имя, Значение);

	Возврат Значение;

КонецФункции

// Обратной функции к СтрокаСсылки у фасада нет, а написание типа контракт не описывает: ссылку строим по UUID и
// принимаем, только если ядро запишет ее той же строкой. Неопределено - не ссылка на банковский счет.
Функция СчетИзСтроки(Значение, Ядро)

	Если ТипЗнч(Значение) <> Тип("Строка") Тогда
		Возврат Неопределено;
	КонецЕсли;
	Части = СтрРазделить(Значение, ":");
	Идентификатор = Части[Части.ВГраница()];
	// Проверка до конструктора: на негодной строке он бросает исключение.
	Если Не СтроковыеФункцииКлиентСервер.ЭтоУникальныйИдентификатор(Идентификатор) Тогда
		Возврат Неопределено;
	КонецЕсли;
	Счет = Справочники.БанковскиеСчета.ПолучитьСсылку(Новый УникальныйИдентификатор(Идентификатор));

	Возврат ?(Ядро.СтрокаСсылки(Счет) = Значение, Счет, Неопределено);

КонецФункции

// Строго YYYY-MM-DD; Неопределено - не дата. Части проверяются до Дата(): несуществующий день бросает исключение.
Функция ДеньИзСтроки(Значение)

	Если ТипЗнч(Значение) <> Тип("Строка") Тогда
		Возврат Неопределено;
	КонецЕсли;
	Части = СтрРазделить(Значение, "-");
	Если Части.Количество() <> 3 Или СтрДлина(Части[0]) <> 4 Или СтрДлина(Части[1]) <> 2 Или СтрДлина(Части[2]) <> 2 Тогда
		Возврат Неопределено;
	КонецЕсли;
	Для Каждого Часть Из Части Цикл
		Если Не СтроковыеФункцииКлиентСервер.ТолькоЦифрыВСтроке(Часть) Тогда
			Возврат Неопределено;
		КонецЕсли;
	КонецЦикла;

	Год = Число(Части[0]);
	Месяц = Число(Части[1]);
	День = Число(Части[2]);
	Если Год < 1 Или Месяц < 1 Или Месяц > 12 Или День < 1 Тогда
		Возврат Неопределено;
	КонецЕсли;
	Если День > День(КонецМесяца(Дата(Год, Месяц, 1))) Тогда
		Возврат Неопределено;
	КонецЕсли;

	Возврат Дата(Год, Месяц, День);

КонецФункции

// ЗаблокироватьУчетнуюЗапись отвечает Ложь и когда занято, и когда нет права: права проверяются заранее.
Функция ЕстьПраваЧтения()

	Состояние = Метаданные.РегистрыСведений.СМП_СостояниеОбменаСБанком;

	Возврат ПравоДоступа("Чтение", Метаданные.Справочники.БанковскиеСчета)
		И ПравоДоступа("Чтение", Метаданные.Справочники.СМП_УчетныеЗаписиБанков)
		И ПравоДоступа("Чтение", Состояние)
		И ПравоДоступа("Изменение", Состояние);

КонецФункции

// Видимость под RLS: агент не должен читать банк по счету, которого пользователь не видит.
Функция СчетВиден(БанковскийСчет)

	Запрос = Новый Запрос(
		"ВЫБРАТЬ РАЗРЕШЕННЫЕ ПЕРВЫЕ 1
		|	БанковскиеСчета.Ссылка КАК Ссылка
		|ИЗ
		|	Справочник.БанковскиеСчета КАК БанковскиеСчета
		|ГДЕ
		|	БанковскиеСчета.Ссылка = &Ссылка");
	Запрос.УстановитьПараметр("Ссылка", БанковскийСчет);

	Возврат Не Запрос.Выполнить().Пустой();

КонецФункции

Функция ОшибкаПараметра(Ядро, Поле, Сообщение, Подсказка)

	Возврат Ядро.Ошибка("PARAM_INVALID", Сообщение, Подсказка, Новый Структура("field", Поле));

КонецФункции

// Только число строк и их дни: тексты и причины отброшенных строк идут от читателя и банка и агенту не передаются.
// Документов по таким строкам не будет, поэтому причину видят и человек в диалоге, и агент.
Функция ПричинаНеполноты(НевалидныеСтроки)

	Если НевалидныеСтроки.Количество() = 0 Тогда
		Возврат "";
	КонецЕсли;

	Дни = Новый СписокЗначений;
	ЕстьБезДня = Ложь;
	Для Каждого Отброшенная Из НевалидныеСтроки Цикл
		Если Не ЗначениеЗаполнено(Отброшенная.Дата) Тогда
			ЕстьБезДня = Истина;
			Продолжить;
		КонецЕсли;
		Если Дни.НайтиПоЗначению(НачалоДня(Отброшенная.Дата)) = Неопределено Тогда
			Дни.Добавить(НачалоДня(Отброшенная.Дата));
		КонецЕсли;
	КонецЦикла;
	Дни.СортироватьПоЗначению();

	// Ядро принимает причину не длиннее 1 000 символов: дней называем не больше, чем помещается.
	МаксДней = 60;
	Части = Новый Массив;
	Для Каждого ДеньСписка Из Дни Цикл
		Если Части.Количество() = МаксДней Тогда
			Прервать;
		КонецЕсли;
		Части.Добавить(Формат(ДеньСписка.Значение, "ДФ=dd.MM.yyyy"));
	КонецЦикла;
	Если Дни.Количество() > МаксДней Тогда
		Части.Добавить(СтрШаблон(НСтр("ru = 'и еще дней: %1'; uk = 'і ще днів: %1'"),
			Формат(Дни.Количество() - МаксДней, "ЧГ=")));
	КонецЕсли;
	Если ЕстьБезДня Тогда
		Части.Добавить(НСтр("ru = 'день неизвестен'; uk = 'день невідомий'"));
	КонецЕсли;

	Возврат СтрШаблон(
		НСтр("ru = 'Отброшено строк выписки: %1, документы по ним не создаются. Дни: %2.';
			|uk = 'Відкинуто рядків виписки: %1, документи за ними не створюються. Дні: %2.'"),
		Формат(НевалидныеСтроки.Количество(), "ЧГ="), СтрСоединить(Части, ", "));

КонецФункции

#КонецОбласти
