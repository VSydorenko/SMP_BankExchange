#Requires -Version 7
<#
Ідентичність спільного ядра пари редакцій: SMB (джерело) і ACC (копія). Саме порівняння робить незмінений
check-core-identity.ps1; тут — дійсний перелік (core.txt мінус явно відкладене) і правила, що не дають перевірці мовчки
нічого не перевірити. Той самий порядок стереже копії тестів читання (дерева tests/src), правила (1), (2), (6), (7):
acc-tests.txt називає об'єкти `<Вид>.<Ім'я>`, а їхні файли (uuid кореня й bytes кожного) перелічуються в дереві SMB.
acc-tests-skip.txt (`<Вид>.<Ім'я> | причина`) називає решту об'єктів SMB, правила (8)–(12).

Рядок відкладеного (-Pending): `<дослівний рядок переліку> | <назва блоку>: <причина>`; порожні рядки й рядки з #
пропускаються.

Червоне:
  (1) обов'язкового файлу чи елемента в копії немає;
  (2) байт чи UUID інший;
  (3) відкладеного рядка немає в переліку (збігається цілком, з урахуванням регістру, а не за префіксом);
  (4) відкладений файл уже є в копії (тож відкласти можна лише перевірку файлу, якого в копії немає);
  (5) відкладений рядок без причини з назвою блоку;
  (6) дійсного об'єкта немає в ChildObjects файлу Configuration.xml копії;
  (7) перевірок виконано нуль або не стільки, скільки рядків переліку мінус рядків відкладеного;
  (8) кореневого об'єкта тестового розширення SMB немає ні в переліку копій, ні в переліку «не копіюється» з причиною;
  (9) переліки називають об'єкт, якого в тестовому розширенні SMB немає;
  (10) об'єкт названо в переліках більше одного разу;
  (11) у копії є зайвий файл скопійованого об'єкта;
  (12) об'єкт із «не копіюється» лежить у дереві копії (крім причини з «своя:»).
(3)–(5) — вада самого переліку відкладеного: поки вона є, решта правил не перевіряється.

Запуск: pwsh -NoProfile -File check-acc-identity.ps1 [-Target <cfe/src ACC>] [-Pending <файл>] [-TestsTarget <tests/src ACC>]
        [-TestsList <файл>] [-TestsSkip <файл>]
Код виходу: 0 — зелене; 1 — червоне; 2 — помилка виклику чи збій самої перевірки.
#>
param(
    [string]$Target = (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/cfe/src'),
    [string]$Pending = (Join-Path $PSScriptRoot 'acc-pending.txt'),
    [string]$TestsTarget = (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/tests/src'),
    [string]$TestsList = (Join-Path $PSScriptRoot 'acc-tests.txt'),
    [string]$TestsSkip = (Join-Path $PSScriptRoot 'acc-tests-skip.txt')
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false, $true)
trap { [Console]::Error.WriteLine("check-acc-identity: ERROR $($_.Exception.Message)"); exit 2 }

$script:violations = 0
function Write-Red([string]$Text) { $script:violations++; Write-Output "ЧЕРВОНЕ $Text" }

function Read-Lines([string]$Path) {
    [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Path).ProviderPath, $Utf8) |
        ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') }
}

# `<Вид>.<Ім'я>` об'єкта за рядком переліку перевірок та всіх об'єктів складу з Configuration.xml дерева.
function Get-ObjectName([string]$Line) {
    $folder, $name, $null = ($Line -split '\s+')[1] -split '/'
    "$($folder -creplace 's$').$($name -creplace '\.xml$')"
}
function Get-Registered([string]$Root) {
    $configuration = [System.Xml.XmlDocument]::new()
    $configuration.Load((Resolve-Path -LiteralPath (Join-Path $Root 'Configuration.xml')).ProviderPath)
    @($configuration.MetaDataObject.Configuration.ChildObjects.ChildNodes | ForEach-Object { "$($_.LocalName).$($_.InnerText)" })
}

# Шлях об'єкта без «.xml»: тека виду — його ім'я з «s» (для видів тестового розширення так і є).
function Get-ObjectPath([string]$Object) { $kind, $name = $Object -split '\.', 2; "${kind}s/$name" }
function Get-ObjectFiles([string]$Root, [string]$Object) {
    $path = Get-ObjectPath $Object
    "$path.xml"
    if (Test-Path -LiteralPath (Join-Path $Root $path)) {
        Get-ChildItem -LiteralPath (Join-Path $Root $path) -Recurse -File |
            ForEach-Object { [System.IO.Path]::GetRelativePath($Root, $_.FullName).Replace('\', '/') }
    }
}

# Одна пара дерев з її переліком перевірок.
function Test-Pair([string[]]$all, [string[]]$deferred, [string]$Source, [string]$Copy) {
    $origin = (Resolve-Path -LiteralPath $Source).ProviderPath
    $root = (Resolve-Path -LiteralPath $Copy).ProviderPath

    $skip = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $before = $script:violations
    foreach ($entry in $deferred) {
        $line, $reason = $entry -split '\|', 2 | ForEach-Object Trim
        if (@($all -ceq $line).Count -ne 1) { Write-Red "(3) відкладеного рядка в переліку немає (або він там не один): $line"; continue }
        [void]$skip.Add($line)
        if ($reason -cnotmatch '^E-\d\S*:\s*\S') { Write-Red "(5) відкладений рядок без причини з назвою блоку: $line" }
        if (Test-Path -LiteralPath (Join-Path $root ($line -split '\s+')[1])) { Write-Red "(4) відкладений файл уже є в копії: $line" }
    }
    if ($script:violations -gt $before) { return }

    $effective = @($all | Where-Object { -not $skip.Contains($_) })
    $temp = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllLines($temp, [string[]]$effective, $Utf8)
        $out = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'check-core-identity.ps1') -List $temp -Editions "$origin,$root")
        $code = $LASTEXITCODE
    } finally {
        Remove-Item -LiteralPath $temp
    }
    if ($code -notin 0, 1 -or -not ("$($out[-1])" -cmatch '^перевірок: (\d+), розбіжностей: (\d+)$')) {
        throw "check-core-identity не дав підсумку, код $code"
    }
    $checked = [int]$Matches[1]
    $reported = [int]$Matches[2]
    $diffs = @($out | Where-Object { $_.StartsWith('DIFF ') })
    if ($diffs.Count -ne $reported -or ($code -eq 1) -ne ($reported -gt 0)) { throw "вивід check-core-identity суперечить коду $code" }

    foreach ($diff in $diffs) {
        $missing = $diff.Contains('[немає елемента ') -or -not (Test-Path -LiteralPath (Join-Path $root ($diff -split '\s+')[2]))
        Write-Red "$(if ($missing) { '(1) файлу чи елемента немає' } else { '(2) байт чи UUID інший' }): $diff"
    }

    $expected = $all.Count - $deferred.Count
    if ($checked -eq 0 -or $checked -ne $expected) {
        Write-Red "(7) виконано перевірок $checked, а має бути $expected (перелік $($all.Count) мінус відкладені $($deferred.Count))"
    }

    # Об'єкт у складі, лише якщо його названо в Configuration.xml: самого файлу замало.
    $registered = Get-Registered $root
    $objects = @($effective | ForEach-Object { Get-ObjectName $_ } | Sort-Object -Unique -CaseSensitive)
    foreach ($object in $objects) {
        if ($registered -cnotcontains $object) { Write-Red "(6) об'єкта немає в ChildObjects файлу Configuration.xml: $object" }
    }
    Write-Output "перевірок: $checked; відкладено рядків: $($deferred.Count); об'єктів звірено зі складом: $($objects.Count)"
}

$core = @(Read-Lines (Join-Path $PSScriptRoot 'core.txt'))
Test-Pair $core @(Read-Lines $Pending) (Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/cfe/src') $Target

$source = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/tests/src')).ProviderPath
$copy = (Resolve-Path -LiteralPath $TestsTarget).ProviderPath
$objects = @(Get-Registered $source)
$copied = @(Read-Lines $TestsList)
$skipped = @(Read-Lines $TestsSkip | Where-Object { $_ -cmatch '\|\s*\S' } | ForEach-Object {
    $name, $reason = $_ -split '\|', 2 | ForEach-Object Trim
    [pscustomobject]@{ Name = $name; Own = $reason.StartsWith('своя:') }
})
$named = @($copied) + @($skipped.Name)
if (-not $objects) { Write-Red '(8) у складі тестового розширення SMB немає жодного об''єкта' }
foreach ($object in $objects) {
    $times = @($named -ceq $object).Count
    if ($times -eq 0) { Write-Red "(8) об'єкта SMB немає ні серед копій тестів, ні в «не копіюється» з причиною: $object" }
    if ($times -gt 1) { Write-Red "(10) об'єкт названо в переліках $times рази: $object" }
}
foreach ($object in @($named | Sort-Object -Unique -CaseSensitive)) {
    if ($objects -cnotcontains $object) { Write-Red "(9) об'єкта немає в тестовому розширенні SMB: $object" }
}
$checks = @()
foreach ($object in $copied | Where-Object { $objects -ccontains $_ }) {
    $files = @(Get-ObjectFiles $source $object)
    $checks += "uuid $($files[0])"
    $checks += $files | ForEach-Object { "bytes $_" }
    foreach ($file in Get-ObjectFiles $copy $object) {
        if ($files -cnotcontains $file -and (Test-Path -LiteralPath (Join-Path $copy $file))) { Write-Red "(11) зайвий файл у копії: $file" }
    }
}
Test-Pair $checks @() $source $copy
$registered = Get-Registered $copy
foreach ($object in $skipped | Where-Object { -not $_.Own -and $copied -cnotcontains $_.Name }) {
    $path = Get-ObjectPath $object.Name
    if ($registered -ccontains $object.Name -or (Test-Path -LiteralPath (Join-Path $copy "$path.xml")) -or
        (Test-Path -LiteralPath (Join-Path $copy $path))) {
        Write-Red "(12) об'єкт із «не копіюється» лежить у дереві копії: $($object.Name)"
    }
}
Write-Output "об'єктів тестового розширення SMB: $($objects.Count); скопійовано: $($copied.Count)"

Write-Output "порушень: $script:violations"
exit ($script:violations ? 1 : 0)
