#Requires -Version 7
<#
Контролі гейтів ядра: кожен гейт мусить уміти впасти. Кожен випадок бере свіжу копію вихідників розширення в тимчасовій
теці, спершу дістає на ній 0, потім робить одну вставку й мусить дістати рівно 1 з єдиним рядком розбіжності чи
знахідки, що називає правило, файл і вставку (у зворотному випадку — 0). Код 2 не зараховується.

Запуск: pwsh -NoProfile -File test-core-gates.ps1
Код виходу: 0 — усі контролі пройшли; 1 — якийсь не пройшов; 2 — збій самого прогону.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false)
trap { [Console]::Error.WriteLine("test-core-gates: ERROR $($_.Exception.Message)"); exit 2 }

$origin = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/cfe/src')).ProviderPath
$coreList = Join-Path $PSScriptRoot 'core.txt'
$identity = Join-Path $PSScriptRoot 'check-core-identity.ps1'
$references = Join-Path $PSScriptRoot 'check-core-references.ps1'
$target = 'CommonModules/СМП_Банки/Ext/Module.bsl'
$work = Join-Path ([System.IO.Path]::GetTempPath()) "core-gates-$PID-$([System.Guid]::NewGuid().ToString('N'))"

function Invoke-Gate([string]$Tool, [string]$Root) {
    $out = if ($Tool -eq 'identity') {
        & pwsh -NoProfile -File $identity -List $coreList -Editions "$origin,$Root" 2>&1
    } else {
        & pwsh -NoProfile -File $references -Root $Root 2>&1
    }
    @{ Code = $LASTEXITCODE; Lines = @($out | ForEach-Object { "$_" }) }
}

# Вставка — нова процедура в кінці модуля ядра.
function Add-Code([string]$Root, [string[]]$Code) {
    $path = Join-Path $Root $target
    $text = "`r`nПроцедура СМП_КонтрольГейта()`r`n" + (($Code | ForEach-Object { "`t$_" }) -join "`r`n") + "`r`nКонецПроцедуры`r`n"
    [System.IO.File]::AppendAllText($path, $text, $Utf8)
}

function Find-Line([string]$Root, [string]$Fragment) {
    $lines = [System.IO.File]::ReadAllLines((Join-Path $Root $target), $Utf8)
    for ($i = $lines.Count - 1; $i -ge 0; $i--) { if ($lines[$i].Contains($Fragment)) { return $i + 1 } }
    throw "вставки немає в копії: $Fragment"
}

function Edit-Byte([string]$Root) {
    $path = Join-Path $Root $target
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $at = [Array]::IndexOf($bytes, [byte]0x20)
    if ($at -lt 0) { throw "немає пробілу для зміни: $target" }
    $bytes[$at] = 0x09
    [System.IO.File]::WriteAllBytes($path, $bytes)
}

function Add-ForeignModule([string]$Root) {
    $dir = Join-Path $Root 'CommonModules/СМП_КонтрольГейта/Ext'
    [void][System.IO.Directory]::CreateDirectory($dir)
    [System.IO.File]::WriteAllText((Join-Path $Root 'CommonModules/СМП_КонтрольГейта.xml'),
        "<MetaDataObject><CommonModule uuid=`"00000000-0000-0000-0000-000000000000`"/></MetaDataObject>`r`n", $Utf8)
    [System.IO.File]::WriteAllText((Join-Path $dir 'Module.bsl'), "Процедура Пусто() Экспорт`r`nКонецПроцедуры`r`n", $Utf8)
}

# Code — рядки вставки; Line — фрагмент того рядка вставки, на який мусить показати знахідка.
$cases = @(
    @{ Name = 'змінений байт'; Tool = 'identity'; Mutate = { param($r) Edit-Byte $r }; Expect = "DIFF bytes     $target" }
    @{ Name = 'правило1'; Code = @('Справочники.Банки.НайтиПоКоду("1");'); Line = 'Справочники.Банки'
        Expect = 'правило1'; What = 'Справочники.Банки.НайтиПоКоду' }
    @{ Name = 'правило2'; Code = @('Т = Тип("СправочникСсылка.Валюты");'); Line = 'Валюты'
        Expect = 'правило2'; What = 'СправочникСсылка.Валюты' }
    @{ Name = 'правило2: обірваний літерал'; Code = @('Т = "Документ." + ИмяДокумента;'); Line = 'Документ.'
        Expect = 'правило2'; What = 'літерал без імені після Документ.' }
    @{ Name = 'правило2: вид без імені в шаблоні'; Code = @('Т = СтрШаблон("ВЫБРАТЬ 1 ИЗ Документ.%1 КАК Д", ИмяДокумента);'); Line = 'Документ.%1'
        Expect = 'правило2'; What = 'літерал без імені після Документ.' }
    @{ Name = 'правило2: обрив у середньому рядку'; Code = @('Т = "ВЫБРАТЬ 1', '|ИЗ', '|	Справочник.', '|КАК К";'); Line = 'Справочник.'
        Expect = 'правило2'; What = 'літерал без імені після Справочник.' }
    @{ Name = 'правило3'; Code = @('УправлениеНебольшойФирмойСервер.Метод();'); Line = 'УправлениеНебольшойФирмойСервер'
        Expect = 'правило3'; What = 'УправлениеНебольшойФирмойСервер.Метод' }
    @{ Name = 'правило4: колекція за ім''ям'; Code = @('Т = Документы[ИмяДокумента];'); Line = 'Документы['
        Expect = 'правило4'; What = 'Документы[…]' }
    @{ Name = 'правило4: Вычислить'; Code = @('Т = Вычислить("1");'); Line = 'Вычислить'
        Expect = 'правило4'; What = 'Вычислить без власника' }
    @{ Name = 'запозичений об''єкт'; Code = @('Документы.ПлатежноеПоручение.СоздатьДокумент();'); Line = 'ПлатежноеПоручение'
        Expect = 'правило1'; What = 'Документы.ПлатежноеПоручение.СоздатьДокумент' }
    # Тип Контрагенты дозволений, а таблиця в запиті однаково червона.
    @{ Name = 'таблиця в рядку-продовженні'; Code = @('Т = "ВЫБРАТЬ', '|	К.Ссылка', '// коментар між рядками', '|ИЗ', '|	Справочник.Контрагенты КАК К";'); Line = 'Справочник.Контрагенты'
        Expect = 'правило2'; What = 'Справочник.Контрагенты' }
    @{ Name = 'інший регістр'; Code = @('сПРАВОЧНИКИ.бАНКИ.НайтиПоКоду("1");'); Line = 'сПРАВОЧНИКИ'
        Expect = 'правило1'; What = 'сПРАВОЧНИКИ.бАНКИ.НайтиПоКоду' }
    @{ Name = 'модуль поза переліками'; Mutate = { param($r) Add-ForeignModule $r }
        Expect = 'ЗНАХІДКА повнота CommonModules/СМП_КонтрольГейта/Ext/Module.bsl ' }
    @{ Name = 'ім''я в коментарі й у НСтр'; Clean = $true; Code = @(
            '// Справочники.Банки.НайтиПоКоду("1"); Тип("СправочникСсылка.Валюты")',
            'Т = НСтр("ru = ''Документ.ПлатежноеПоручение не найден'';',
            '|uk = ''Документ.ПлатежноеПоручение не знайдено''"); // Вычислить("1")',
            'Т = НСтр("ru = ''Не заполнен Документ. Далее''; uk = ''Не заповнено Документ. Далі''");') }
)

$failed = 0
$n = 0
try {
    foreach ($case in $cases) {
        $n++
        $tool = if ($case.Tool) { $case.Tool } else { 'refs' }
        $root = Join-Path $work "$n"
        [void][System.IO.Directory]::CreateDirectory($root)
        Copy-Item -Path (Join-Path $origin '*') -Destination $root -Recurse
        $before = Invoke-Gate $tool $root
        if ($case.Mutate) { & $case.Mutate $root } else { Add-Code $root $case.Code }
        $after = Invoke-Gate $tool $root
        $hits = @($after.Lines | Where-Object { $_ -cmatch '^(ЗНАХІДКА|DIFF) ' })

        $problem = ''
        if ($before.Code -ne 0) { $problem = "на незміненій копії код $($before.Code)" }
        elseif ($case.Clean) {
            if ($after.Code -ne 0 -or $hits.Count -ne 0) { $problem = "очікувано 0 без знахідок, код $($after.Code), знахідок $($hits.Count)" }
        } elseif ($after.Code -ne 1 -or $hits.Count -ne 1) {
            $problem = "очікувано код 1 і один рядок, код $($after.Code), рядків $($hits.Count)"
        } else {
            $expected = if ($case.Code) {
                "ЗНАХІДКА $($case.Expect) ${target}:$(Find-Line $root $case.Line) (СМП_КонтрольГейта) $($case.What)"
            } else { $case.Expect }
            if (-not $hits[0].StartsWith($expected, [StringComparison]::Ordinal)) { $problem = "очікувано «$expected»" }
        }

        if ($problem -eq '') {
            Write-Output "OK    $($case.Name): $(if ($case.Clean) { '0 → 0' } else { "0 → 1  $($hits[0])" })"
        } else {
            $failed++
            Write-Output "FAIL  $($case.Name): $problem"
            ($before.Lines + $after.Lines) | Select-Object -Last 15 | ForEach-Object { Write-Output "      $_" }
        }
    }
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
Write-Output "контролів: $($cases.Count), не пройшли: $failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
