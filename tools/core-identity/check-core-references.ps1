#Requires -Version 7
<#
Гейт імен бази в модулях ядра. Межа ядра: ядро не звертається до того, чим бази редакцій різняться.

Скануються модулі з рядків `bytes …​.bsl` переліку ядра (-List). Коментарі не скануються, як і перший аргумент НСтр.
Вид і регістр літер не мають значення; види — російською й англійською.

  повнота  — кожен власний (не запозичений) модуль розширення є або в ядрі, або в not-core.txt з причиною
             «адаптація», «E-5» чи «ділить задача N»;
  правило1 — об'єкт метаданих поза власними й дозволеними (`Справочники.Х`, `Метаданные.Документы.Х`);
  правило2 — рядковий літерал з `<вид>[Ссылка|Объект|Менеджер|…].<Ім'я>` поза власними й дозволеними, зокрема Тип("…"),
             текст запиту й рядки-продовження; `<вид>.` без імені після крапки (`Документ.%1`, обрив рядка). Пробіли
             навколо крапки не ховають імені. Дозволений тип — лише з `Ссылка`: таблиця бази в тексті запиту червона,
             навіть коли ім'я дозволене як тип;
  правило3 — невідоме ім'я перед крапкою: не змінна, не власний загальний модуль, не платформне ім'я (-Platform) і не
             дозволений метод бази;
  правило4 — звернення за обчисленим іменем: `Документы[…]`, `Метаданные[…]`, колекція менеджерів без імені об'єкта
             (`С = Справочники`), `Вычислить`, `Выполнить` без власника.

Дозволені імена (-Allowed), рядок — `<категорія> <ім'я> <причина>`:
  тип   <Вид>.<Ім'я>          — тип посилання в рядку: Тип("СправочникСсылка.Організації");
  член  <Вид>.<Ім'я>.<Член>   — звернення в коді: Справочники.Пользователи.ПустаяСсылка;
  метод <Модуль>.<Метод>      — метод загального модуля бази.

Чого гейт не бачить:
  - реквізитів через крапку й у рядку імен полів, глобальних викликів без префікса;
  - імені, складеного з кількох частин, і виду з крапкою на різних рядках літерала;
  - імен у параметрі платформного методу: РольДоступна("…"), Метаданные.НайтиПоПолномуИмени("…");
  - аргументів дозволеного методу бази;
  - псевдоніма: звернення через змінну, якій присвоєно Метаданные або загальний модуль бази (М = УправлениеНебольшойФирмойСервер; М.Метод());
  - обходу колекції метаданих (`Из Метаданные.Документы`) з читанням імен далі;
  - затінення: ім'я модуля бази, яке в методі є ще й змінною, вважається змінною.

Запуск:
  pwsh -NoProfile -File check-core-references.ps1 [-Root <cfe/src>] [-List …] [-NotCore …] [-Allowed …] [-Platform …]
Код виходу: 0 — чисто; 1 — є знахідки; 2 — помилка виклику, порожній перелік, нуль модулів, відсутній файл, внутрішній збій.
#>
param(
    [string]$Root = '',
    [string]$List = '',
    [string]$NotCore = '',
    [string]$Allowed = '',
    [string]$Platform = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false, $true)

function Stop-Call([string]$Message) {
    [Console]::Error.WriteLine("check-core-references: ERROR $Message")
    exit 2
}

trap { Stop-Call "внутрішній збій: $($_.Exception.Message) ($($_.InvocationInfo.ScriptLineNumber))" }

if ($args.Count -gt 0) { Stop-Call "зайві аргументи: $($args -join ' ')" }
if ($Root -eq '') { $Root = Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/cfe/src' }
if ($List -eq '') { $List = Join-Path $PSScriptRoot 'core.txt' }
if ($NotCore -eq '') { $NotCore = Join-Path $PSScriptRoot 'not-core.txt' }
if ($Allowed -eq '') { $Allowed = Join-Path $PSScriptRoot 'allowed-names.txt' }
if ($Platform -eq '') { $Platform = Join-Path $PSScriptRoot 'platform-names.txt' }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { Stop-Call "корінь розширення не знайдено: '$Root'" }
foreach ($f in $List, $NotCore, $Allowed, $Platform) {
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Stop-Call "файл не знайдено: '$f'" }
}
$Root = (Resolve-Path -LiteralPath $Root).ProviderPath

function New-Set { , [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
function New-Map { , [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase) }

function Read-Lines([string]$Path) {
    [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Path).ProviderPath, $Utf8) |
        ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' -and -not $_.StartsWith('#') }
}

# ---- Види метаданих ------------------------------------------------------------------------------------------------
# Тека вивантаження | вид в однині (рядки) ru en | колекція менеджерів ru en. Порожня колекція — лише в Метаданные.
$kindTable = @(
    'Constants|Константа|Constant|Константы|Constants'
    'Catalogs|Справочник|Catalog|Справочники|Catalogs'
    'Documents|Документ|Document|Документы|Documents'
    'DocumentJournals|ЖурналДокументов|DocumentJournal|ЖурналыДокументов|DocumentJournals'
    'Enums|Перечисление|Enum|Перечисления|Enums'
    'Reports|Отчет|Report|Отчеты|Reports'
    'DataProcessors|Обработка|DataProcessor|Обработки|DataProcessors'
    'ChartsOfCharacteristicTypes|ПланВидовХарактеристик|ChartOfCharacteristicTypes|ПланыВидовХарактеристик|ChartsOfCharacteristicTypes'
    'ChartsOfAccounts|ПланСчетов|ChartOfAccounts|ПланыСчетов|ChartsOfAccounts'
    'ChartsOfCalculationTypes|ПланВидовРасчета|ChartOfCalculationTypes|ПланыВидовРасчета|ChartsOfCalculationTypes'
    'InformationRegisters|РегистрСведений|InformationRegister|РегистрыСведений|InformationRegisters'
    'AccumulationRegisters|РегистрНакопления|AccumulationRegister|РегистрыНакопления|AccumulationRegisters'
    'AccountingRegisters|РегистрБухгалтерии|AccountingRegister|РегистрыБухгалтерии|AccountingRegisters'
    'CalculationRegisters|РегистрРасчета|CalculationRegister|РегистрыРасчета|CalculationRegisters'
    'BusinessProcesses|БизнесПроцесс|BusinessProcess|БизнесПроцессы|BusinessProcesses'
    'Tasks|Задача|Task|Задачи|Tasks'
    'ExchangePlans|ПланОбмена|ExchangePlan|ПланыОбмена|ExchangePlans'
    'FilterCriteria|КритерийОтбора|FilterCriterion|КритерииОтбора|FilterCriteria'
    'Sequences|Последовательность|Sequence|Последовательности|Sequences'
)
# Колекції Метаданные без менеджера в глобальному контексті з тим самим іменем (або менеджер із методами, а не об'єктами).
$metadataOnly = @(
    'SessionParameters|ПараметрыСеанса|SessionParameters'
    'CommonModules|ОбщиеМодули|CommonModules'
    'CommonForms|ОбщиеФормы|CommonForms'
    'CommonTemplates|ОбщиеМакеты|CommonTemplates'
    'CommonCommands|ОбщиеКоманды|CommonCommands'
    'CommonPictures|ОбщиеКартинки|CommonPictures'
    'CommonAttributes|ОбщиеРеквизиты|CommonAttributes'
    'Roles|Роли|Roles'
    'ScheduledJobs|РегламентныеЗадания|ScheduledJobs'
    'FunctionalOptions|ФункциональныеОпции|FunctionalOptions'
    'Subsystems|Подсистемы|Subsystems'
    'EventSubscriptions|ПодпискиНаСобытия|EventSubscriptions'
    'DefinedTypes|ОпределяемыеТипы|DefinedTypes'
    'XDTOPackages|ПакетыXDTO|XDTOPackages'
    'HTTPServices|HTTPСервисы|HTTPServices'
    'WebServices|WebСервисы|WebServices'
    'SettingsStorages|ХранилищаНастроек|SettingsStorages'
)
$singular = New-Map      # вид в рядку -> тека
$canon = New-Map         # вид в рядку -> вид російською (для allowed-names)
$collection = New-Map    # колекція менеджерів у коді -> тека
$folderKind = New-Map    # тека -> вид російською
$metaColl = New-Map      # колекція в Метаданные. -> тека
foreach ($row in $kindTable) {
    $p = $row.Split('|')
    foreach ($s in $p[1], $p[2]) { $singular[$s] = $p[0]; $canon[$s] = $p[1] }
    foreach ($c in $p[3], $p[4]) { $collection[$c] = $p[0]; $metaColl[$c] = $p[0] }
    $folderKind[$p[0]] = $p[1]
}
foreach ($row in $metadataOnly) {
    $p = $row.Split('|')
    foreach ($c in $p[1], $p[2]) { $metaColl[$c] = $p[0] }
    $folderKind[$p[0]] = $p[1]
}
# Імена загальних форм, макетів і визначуваних типів пишуть рядком з видом в однині: ОткрытьФорму("ОбщаяФорма.Х"),
# Тип("ОпределяемыйТип.Х").
foreach ($row in 'CommonForms|ОбщаяФорма|CommonForm', 'CommonTemplates|ОбщийМакет|CommonTemplate', 'DefinedTypes|ОпределяемыйТип|DefinedType') {
    $p = $row.Split('|')
    foreach ($s in $p[1], $p[2]) { $singular[$s] = $p[0]; $canon[$s] = $p[1] }
}
$collection['ПараметрыСеанса'] = 'SessionParameters'
$collection['SessionParameters'] = 'SessionParameters'

$suffix = 'Ссылка|Ref|Объект|Object|МенеджерЗаписи|RecordManager|МенеджерЗначения|ValueManager|Менеджер|Manager|' +
    'НаборЗаписей|RecordSet|КлючЗаписи|RecordKey|Выборка|Selection|Список|List|' +
    'ТабличнаяЧастьСтрока|TabularSectionRow|ТабличнаяЧасть|TabularSection'
$kindAlt = ($singular.Keys | Sort-Object Length -Descending) -join '|'
$rxOpt = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'
# Пробіли навколо крапки мова запитів дозволяє. «Без імені» — за крапкою не літера й не «_»: `Документ.%1`,
# `Документ.#Х#`, кінець рядка літерала.
$rxHead = '(?<![\p{L}\p{N}_.])(' + $kindAlt + ')(' + $suffix + ')?\s*\.'
$rxName = [regex]::new($rxHead + '\s*([\p{L}_][\p{L}\p{N}_]*)', $rxOpt)
$rxBroken = [regex]::new($rxHead + '(?!\s*[\p{L}_])', $rxOpt)

# ---- Власні об'єкти ------------------------------------------------------------------------------------------------
function Test-Adopted([string]$Xml) {
    [System.IO.File]::ReadAllText($Xml, $Utf8) -match '<ObjectBelonging>Adopted</ObjectBelonging>'
}

$own = @{}
foreach ($dir in [System.IO.Directory]::GetDirectories($Root)) {
    $folder = [System.IO.Path]::GetFileName($dir)
    $set = New-Set
    foreach ($xml in [System.IO.Directory]::GetFiles($dir, '*.xml')) {
        if (-not (Test-Adopted $xml)) { [void]$set.Add([System.IO.Path]::GetFileNameWithoutExtension($xml)) }
    }
    $own[$folder] = $set
}
function Test-Own([string]$Folder, [string]$Name) { $own.ContainsKey($Folder) -and $own[$Folder].Contains($Name) }

# ---- Переліки ------------------------------------------------------------------------------------------------------
$coreModules = [System.Collections.Generic.List[string]]::new()
$coreSet = New-Set
foreach ($line in (Read-Lines $List)) {
    $p = @($line -split '\s+')
    if ($p.Count -lt 2) { Stop-Call "неповний рядок переліку ядра: $line" }
    if ($p[0] -eq 'bytes' -and $p[1] -like '*.bsl') {
        if (-not $coreSet.Add($p[1])) { Stop-Call "модуль двічі в переліку ядра: $($p[1])" }
        $coreModules.Add($p[1])
    }
}
if ($coreModules.Count -eq 0) { Stop-Call "нуль модулів у переліку ядра: '$List'" }
foreach ($rel in $coreModules) {
    if (-not (Test-Path -LiteralPath (Join-Path $Root $rel) -PathType Leaf)) { Stop-Call "модуля з переліку ядра немає: $rel" }
}

$notCoreSet = New-Set
foreach ($line in (Read-Lines $NotCore)) {
    $p = @($line -split '\s+', 2)
    if ($p.Count -lt 2 -or $p[1] -notmatch '^(адаптація|E-5|ділить задача \d+)(\W|$)') { Stop-Call "not-core: потрібна причина «адаптація», «E-5» чи «ділить задача N»: $line" }
    if (-not (Test-Path -LiteralPath (Join-Path $Root $p[0]) -PathType Leaf)) { Stop-Call "модуля з not-core немає: $($p[0])" }
    if ($coreSet.Contains($p[0])) { Stop-Call "модуль і в ядрі, і в not-core: $($p[0])" }
    [void]$notCoreSet.Add($p[0])
}

$allowedType = New-Set; $allowedMember = New-Set; $allowedMethod = New-Set
foreach ($line in (Read-Lines $Allowed)) {
    $p = @($line -split '\s+', 3)
    if ($p.Count -lt 3) { Stop-Call "дозволене ім'я без причини: $line" }
    switch ($p[0]) {
        'тип' { [void]$allowedType.Add($p[1]) }
        'член' { [void]$allowedMember.Add($p[1]) }
        'метод' { [void]$allowedMethod.Add($p[1]) }
        default { Stop-Call "невідома категорія дозволеного імені: $line" }
    }
}
$platformSet = New-Set
foreach ($line in (Read-Lines $Platform)) { [void]$platformSet.Add(@($line -split '\s+')[0]) }
if ($platformSet.Count -eq 0) { Stop-Call "порожній перелік платформних імен: '$Platform'" }

# ---- Лексер --------------------------------------------------------------------------------------------------------
$rxToken = [regex]::new(
    '(?<nl>\n)|(?<ws>[ \t\r\f\u00A0\uFEFF]+)|(?<str>"(?>(?:""|[^"\n]+|\n(?:[ \t\r]*(?://[^\n]*)?\n)*[ \t]*\|)*)")|' +
    '(?<com>//[^\n]*)|(?<pre>#[^\n]*)|(?<dir>&[\p{L}_][\p{L}\p{N}_]*)|(?<date>''[^''\n]*'')|' +
    '(?<id>[\p{L}_][\p{L}\p{N}_]*)|(?<num>\d+(?:\.\d+)?)|(?<p>.)')

function Get-Tokens([string]$Text, [string]$Rel) {
    $tokens = [System.Collections.Generic.List[object]]::new()
    $line = 1
    foreach ($m in $rxToken.Matches($Text)) {
        if ($m.Groups['nl'].Success) { $line++; continue }
        if ($m.Groups['id'].Success) { $tokens.Add(@{ T = 'id'; V = $m.Value; L = $line }); continue }
        if ($m.Groups['p'].Success) {
            if ($m.Value -eq '"') { throw "незакритий рядковий літерал: ${Rel}:$line" }
            $tokens.Add(@{ T = 'p'; V = $m.Value; L = $line }); continue
        }
        if ($m.Groups['str'].Success) {
            # Значення літерала по рядках: без лапок, без «|» і без коментарів між рядками-продовженнями.
            $parts = [System.Collections.Generic.List[object]]::new()
            $raw = $m.Value.Substring(1, $m.Length - 2).Split("`n")
            for ($i = 0; $i -lt $raw.Count; $i++) {
                $s = $raw[$i].TrimEnd("`r")
                if ($i -gt 0) {
                    if ($s -notmatch '^[ \t]*\|') { continue }
                    $s = $s -replace '^[ \t]*\|', ''
                }
                $parts.Add(@{ L = $line + $i; V = $s.Replace('""', '"') })
            }
            $tokens.Add(@{ T = 'str'; V = $m.Value; L = $line; Parts = $parts })
            $line += $raw.Count - 1
            continue
        }
        if ($m.Groups['num'].Success -or $m.Groups['date'].Success) { $tokens.Add(@{ T = 'lit'; V = $m.Value; L = $line }) }
    }
    , $tokens
}

# ---- Правила -------------------------------------------------------------------------------------------------------
$script:findings = 0
function Add-Finding([string]$Rule, [string]$Where, [string]$What) {
    $script:findings++
    Write-Output "ЗНАХІДКА $Rule $Where $What"
}

$starters = New-Set
foreach ($w in ';', ':', 'Тогда', 'Then', 'Иначе', 'Else', 'Цикл', 'Do', 'Попытка', 'Try', 'Исключение', 'Except') { [void]$starters.Add($w) }
$kwProc = New-Set; foreach ($w in 'Процедура', 'Функция', 'Procedure', 'Function') { [void]$kwProc.Add($w) }
$kwEnd = New-Set; foreach ($w in 'КонецПроцедуры', 'КонецФункции', 'EndProcedure', 'EndFunction') { [void]$kwEnd.Add($w) }
$kwVar = New-Set; foreach ($w in 'Перем', 'Var') { [void]$kwVar.Add($w) }
$kwFor = New-Set; foreach ($w in 'Для', 'For') { [void]$kwFor.Add($w) }
$kwEach = New-Set; foreach ($w in 'Каждого', 'Each') { [void]$kwEach.Add($w) }
$kwVal = New-Set; foreach ($w in 'Знач', 'Val') { [void]$kwVal.Add($w) }
$kwExport = New-Set; foreach ($w in 'Экспорт', 'Export') { [void]$kwExport.Add($w) }
$kwEval = New-Set; foreach ($w in 'Вычислить', 'Eval', 'Выполнить', 'Execute') { [void]$kwEval.Add($w) }
$kwMeta = New-Set; foreach ($w in 'Метаданные', 'Metadata') { [void]$kwMeta.Add($w) }
$kwNStr = New-Set; foreach ($w in 'НСтр', 'NStr') { [void]$kwNStr.Add($w) }

# Реквізити власного об'єкта видно в модулі об'єкта й набору записів без префікса.
function Get-ObjectNames([string]$Rel) {
    $set = New-Set
    if ($Rel -notmatch '^([^/]+)/([^/]+)/Ext/(ObjectModule|RecordSetModule)\.bsl$') { return , $set }
    $xml = [System.IO.File]::ReadAllText((Join-Path $Root "$($Matches[1])/$($Matches[2]).xml"), $Utf8)
    foreach ($m in [regex]::Matches($xml, '<(?:Attribute|TabularSection|Dimension|Resource) uuid="[0-9a-f-]{36}">(?:(?!<Name>).)*<Name>([^<]+)</Name>', 'Singleline')) {
        [void]$set.Add($m.Groups[1].Value)
    }
    foreach ($w in 'Ссылка', 'ПометкаУдаления', 'Код', 'Наименование', 'Родитель', 'Владелец', 'ЭтоГруппа', 'Предопределенный',
        'ИмяПредопределенныхДанных', 'Дата', 'Номер', 'Проведен', 'ДополнительныеСвойства', 'ОбменДанными', 'Движения', 'Отбор') { [void]$set.Add($w) }
    , $set
}

function Test-Module([string]$Rel) {
    $tk = Get-Tokens ([System.IO.File]::ReadAllText((Join-Path $Root $Rel), $Utf8)) $Rel
    $n = $tk.Count
    function V([int]$i) { if ($i -ge 0 -and $i -lt $n -and $tk[$i].T -ne 'str') { $tk[$i].V } else { '' } }
    function IsId([int]$i) { $i -ge 0 -and $i -lt $n -and $tk[$i].T -eq 'id' }

    $moduleVars = Get-ObjectNames $Rel
    $scopeOf = [object[]]::new($n)       # локальні змінні методу, якому належить токен
    $methodOf = [string[]]::new($n)      # ім'я методу токена — лише для тексту знахідки
    $headerEnd = [System.Collections.Generic.HashSet[int]]::new()
    $declName = [System.Collections.Generic.HashSet[int]]::new()

    # Прохід 1: методи, параметри, змінні.
    $local = $null
    $method = ''
    for ($i = 0; $i -lt $n; $i++) {
        $scopeOf[$i] = $local
        $methodOf[$i] = $method
        if (-not (IsId $i) -or (V ($i - 1)) -eq '.') { continue }
        $w = $tk[$i].V
        if ($kwProc.Contains($w) -and (IsId ($i + 1)) -and (V ($i + 2)) -eq '(') {
            $local = New-Set
            $method = " ($(V ($i + 1)))"
            [void]$declName.Add($i + 1)
            $depth = 0
            for ($j = $i + 2; $j -lt $n; $j++) {
                $v = V $j
                if ($v -eq '(') { $depth++ }
                elseif ($v -eq ')') { $depth--; if ($depth -eq 0) { break } }
                elseif ($depth -eq 1 -and (IsId $j) -and -not $kwVal.Contains($v) -and ((V ($j - 1)) -in '(', ',' -or $kwVal.Contains((V ($j - 1))))) { [void]$local.Add($v) }
            }
            if ($kwExport.Contains((V ($j + 1)))) { $j++ }
            [void]$headerEnd.Add($j)
            for ($k = $i; $k -le $j -and $k -lt $n; $k++) { $scopeOf[$k] = $local; $methodOf[$k] = $method }
            $i = $j
            continue
        }
        if ($kwEnd.Contains($w)) { $local = $null; $method = ''; continue }
        # Не `$target = if …`: вираз розгортає порожню множину в $null.
        if ($null -ne $local) { $target = $local } else { $target = $moduleVars }
        if ($kwVar.Contains($w)) {
            for ($j = $i + 1; $j -lt $n -and (V $j) -ne ';'; $j++) {
                if ((IsId $j) -and -not $kwExport.Contains((V $j))) { [void]$target.Add((V $j)) }
                $scopeOf[$j] = $local
                $methodOf[$j] = $method
            }
            continue
        }
        if ($kwFor.Contains($w)) {
            $j = if ($kwEach.Contains((V ($i + 1)))) { $i + 2 } else { $i + 1 }
            if (IsId $j) { [void]$target.Add((V $j)) }
            continue
        }
        if ((V ($i + 1)) -eq '=' -and ($i -eq 0 -or $headerEnd.Contains($i - 1) -or $starters.Contains((V ($i - 1))))) { [void]$target.Add($w) }
    }

    # Прохід 2: правила.
    $skipLiteral = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt $n; $i++) {
        $t = $tk[$i]
        if ($t.T -eq 'str') {
            if (-not $skipLiteral.Contains($i)) { Test-Literal $t $Rel $methodOf[$i] }
            continue
        }
        if ($t.T -ne 'id') { continue }
        $w = $t.V
        if ((V ($i - 1)) -eq '.') { continue }
        # Не скануються лише літерал, що є першим аргументом глобальної НСтр.
        if ($kwNStr.Contains($w) -and (V ($i + 1)) -eq '(') { [void]$skipLiteral.Add($i + 2) }
        $where = "${Rel}:$($t.L)$($methodOf[$i])"
        if ($kwEval.Contains($w) -and -not $declName.Contains($i)) { Add-Finding 'правило4' $where "$w без власника"; continue }

        if (($collection.ContainsKey($w) -or $kwMeta.Contains($w)) -and (V ($i + 1)) -eq '[') { Add-Finding 'правило4' $where "$w[…]"; continue }
        if ($collection.ContainsKey($w) -and (V ($i + 1)) -notin '.', '(') { Add-Finding 'правило4' $where "$w без імені об'єкта"; continue }
        if ((V ($i + 1)) -ne '.') { continue }

        if ($kwMeta.Contains($w)) {
            $coll = V ($i + 2)
            if ($metaColl.ContainsKey($coll)) {
                if ((V ($i + 3)) -eq '[') { Add-Finding 'правило4' $where "$w.$coll[…]" }
                elseif ((V ($i + 3)) -eq '.' -and (IsId ($i + 4)) -and -not (Test-Own $metaColl[$coll] (V ($i + 4)))) {
                    Add-Finding 'правило1' $where "$w.$coll.$(V ($i + 4))"
                }
            } elseif ((V ($i + 3)) -ne '(') {
                # Не метод і не відома колекція: властивість конфігурації чи колекція, якої гейт не знає.
                Add-Finding 'правило1' $where "$w.$coll"
            }
            continue
        }
        if ($collection.ContainsKey($w)) {
            $name = V ($i + 2)
            $folder = $collection[$w]
            if (Test-Own $folder $name) { continue }
            $member = if ((V ($i + 3)) -eq '.') { V ($i + 4) } else { '' }
            if ($member -ne '' -and $folderKind.ContainsKey($folder) -and $allowedMember.Contains("$($folderKind[$folder]).$name.$member")) { continue }
            Add-Finding 'правило1' $where "$w.$name$(if ($member -ne '') { ".$member" })"
            continue
        }
        if (($null -ne $scopeOf[$i] -and $scopeOf[$i].Contains($w)) -or $moduleVars.Contains($w)) { continue }
        if ((Test-Own 'CommonModules' $w) -or $platformSet.Contains($w)) { continue }
        if ($allowedMethod.Contains("$w.$(V ($i + 2))")) { continue }
        Add-Finding 'правило3' $where "$w.$(V ($i + 2))"
    }
}

function Test-Literal($Token, [string]$Rel, [string]$Method) {
    foreach ($part in $Token.Parts) {
        foreach ($m in $rxBroken.Matches($part.V)) {
            Add-Finding 'правило2' "${Rel}:$($part.L)$Method" "літерал без імені після $($m.Value.Trim())"
        }
        foreach ($m in $rxName.Matches($part.V)) {
            $kind = $m.Groups[1].Value
            $name = $m.Groups[3].Value
            if (Test-Own $singular[$kind] $name) { continue }
            if ($m.Groups[2].Value -in 'Ссылка', 'Ref' -and $allowedType.Contains("$($canon[$kind]).$name")) { continue }
            Add-Finding 'правило2' "${Rel}:$($part.L)$Method" $m.Value
        }
    }
}

# ---- Повнота -------------------------------------------------------------------------------------------------------
foreach ($file in [System.IO.Directory]::GetFiles($Root, '*.bsl', 'AllDirectories')) {
    $rel = [System.IO.Path]::GetRelativePath($Root, $file).Replace('\', '/')
    if ($coreSet.Contains($rel) -or $notCoreSet.Contains($rel)) { continue }
    # Власність визначає XML форми, а для решти модулів — XML об'єкта; модулі кореня розширення завжди власні.
    $p = $rel.Split('/')
    if ($p[0] -ne 'Ext') {
        $xml = if ($p.Count -gt 3 -and $p[2] -eq 'Forms') { "$($p[0])/$($p[1])/Forms/$($p[3]).xml" } else { "$($p[0])/$($p[1]).xml" }
        if (Test-Adopted (Join-Path $Root $xml)) { continue }
    }
    Add-Finding 'повнота' $rel 'модуля немає ні в core.txt, ні в not-core.txt'
}

foreach ($rel in $coreModules) { Test-Module $rel }

Write-Output "модулів: $($coreModules.Count), знахідок: $($script:findings)"
if ($script:findings -gt 0) { exit 1 } else { exit 0 }
