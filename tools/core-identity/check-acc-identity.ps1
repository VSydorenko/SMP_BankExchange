#Requires -Version 7
<#
Ідентичність пари редакцій SMB (джерело) і ACC (копія): дійсний перелік = повний мінус явно відкладене, порівнює
незмінений check-core-identity.ps1. Пари: ядро (core.txt, відкладене acc-pending.txt) і тести (усі файли всіх об'єктів
складу tests/src SMB, відкладені об'єкти acc-tests-skip.txt). Відкладене: `<що> | <блок>: <пояснення>`; для тестів замість
блоку - і підстава.
Червоне: (1) файлу чи елемента копії немає; (2) байт чи UUID інший; (3) відкладеного немає в повному переліку;
(4) відкладений файл уже є в копії; (5) відкладене без причини (ядро - без блоку E-…); (6) об'єкта немає в Configuration.xml копії;
(7) перевірок нуль або не «перелік мінус відкладені»; (11) у копії зайвий файл об'єкта, чий XML звіряється, або
зайвий об'єкт тестів.
(3)-(5) - вада самого відкладеного: поки вона є, решта правил пари не перевіряється.
Код виходу: 0 - зелене; 1 - червоне; 2 - помилка виклику чи збій самої перевірки.
#>
param(
    [string]$Target = (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/cfe/src'),
    [string]$Pending = (Join-Path $PSScriptRoot 'acc-pending.txt'),
    [string]$TestsSource = (Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/tests/src'),
    [string]$TestsTarget = (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/tests/src'),
    [string]$TestsSkip = (Join-Path $PSScriptRoot 'acc-tests-skip.txt')
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false, $true)
trap { [Console]::Error.WriteLine("check-acc-identity: ERROR $($_.Exception.Message)"); exit 2 }

# Власні об'єкти тестів бухгалтерії (мова й ролі під свою конфігурацію, свій контроль харнеса) - поза порівнянням.
$own = 'Language.Русский', 'Role.СМП_ОсновнаяРоль', 'Role.ПолныеПрава', 'CommonModule.СМП_ТестыКонтрольХарнеса'

$script:violations = 0
function Write-Red([string]$Text) { $script:violations++; Write-Output "ЧЕРВОНЕ $Text" }

function Read-Lines([string]$Path) {
    [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Path).ProviderPath, $Utf8) |
        ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') }
}

# Об'єкти складу з Configuration.xml дерева: `<Вид>.<Ім'я>`.
function Get-Registered([string]$Root) {
    $configuration = [System.Xml.XmlDocument]::new()
    $configuration.Load((Resolve-Path -LiteralPath (Join-Path $Root 'Configuration.xml')).ProviderPath)
    @($configuration.MetaDataObject.Configuration.ChildObjects.ChildNodes | ForEach-Object { "$($_.LocalName).$($_.InnerText)" })
}

function Get-Files([string]$Root, [string]$Folder) {
    if (Test-Path -LiteralPath (Join-Path $Root $Folder)) {
        Get-ChildItem -LiteralPath (Join-Path $Root $Folder) -Recurse -File |
            ForEach-Object { [System.IO.Path]::GetRelativePath($Root, $_.FullName).Replace('\', '/') }
    }
}

# Одна пара дерев: повний перелік перевірок і відкладене (`<рядок переліку> | <причина>`; $Ground - чим причина починається).
function Test-Pair([string[]]$All, [string[]]$Deferred, [string]$Ground, [string]$Source, [string]$Copy) {
    $origin = (Resolve-Path -LiteralPath $Source).ProviderPath
    $root = (Resolve-Path -LiteralPath $Copy).ProviderPath

    $skip = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $before = $script:violations
    foreach ($entry in $Deferred) {
        $line, $reason = $entry -split '\|', 2 | ForEach-Object Trim
        if (@($All -ceq $line).Count -ne 1) { Write-Red "(3) відкладеного в переліку немає (або він там не один): $line"; continue }
        [void]$skip.Add($line)
        if ($reason -cnotmatch "^${Ground}:\s*\S") { Write-Red "(5) відкладене без причини: $line" }
        if (Test-Path -LiteralPath (Join-Path $root ($line -split '\s+')[1])) { Write-Red "(4) відкладений файл уже є в копії: $line" }
    }
    if ($script:violations -gt $before) { return }

    $effective = @($All | Where-Object { -not $skip.Contains($_) })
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
    $expected = $All.Count - $Deferred.Count
    if ($checked -eq 0 -or $checked -ne $expected) {
        Write-Red "(7) виконано перевірок $checked, а має бути $expected (перелік $($All.Count) мінус відкладені $($Deferred.Count))"
    }

    # Об'єкт у складі, лише якщо його названо в Configuration.xml: самого файлу замало.
    $registered = Get-Registered $root
    $objects = @($effective | ForEach-Object {
        $folder, $name, $null = ($_ -split '\s+')[1] -split '/'
        "$($folder -creplace 's$').$($name -creplace '\.xml$')"
    } | Sort-Object -Unique -CaseSensitive)
    foreach ($object in $objects) {
        if ($registered -cnotcontains $object) { Write-Red "(6) об'єкта немає в ChildObjects файлу Configuration.xml: $object" }
    }
    foreach ($line in $effective -cmatch '^bytes [^/]+/[^/]+\.xml$') {
        foreach ($file in Get-Files $root ($line.Substring(6) -replace '\.xml$')) {
            if (-not (Test-Path -LiteralPath (Join-Path $origin $file))) { Write-Red "(11) зайвий файл у копії: $file" }
        }
    }
    Write-Output "перевірок: $checked; відкладено: $($Deferred.Count); об'єктів звірено зі складом: $($objects.Count)"
}

Test-Pair @(Read-Lines (Join-Path $PSScriptRoot 'core.txt')) @(Read-Lines $Pending) 'E-\d\S*' `
    (Join-Path $PSScriptRoot '../../SMP_BankExchange_SMB/cfe/src') $Target

# Повний перелік тестів - з дерева SMB; відкладений об'єкт розгортається в його рядки (невідомий лишається собою: (3)).
$checks = [ordered]@{}
foreach ($object in Get-Registered $TestsSource | Where-Object { $own -cnotcontains $_ }) {
    $kind, $name = $object -split '\.', 2
    $path = "${kind}s/$name"
    $checks[$object] = @("uuid $path.xml", "bytes $path.xml") + @(Get-Files (Resolve-Path $TestsSource).ProviderPath $path | ForEach-Object { "bytes $_" })
}
$deferred = foreach ($entry in Read-Lines $TestsSkip) {
    $object, $reason = $entry -split '\|', 2 | ForEach-Object Trim
    foreach ($line in $(if ($checks.Contains($object)) { $checks[$object] } else { $object })) { "$line | $reason" }
}
Test-Pair @($checks.Values | ForEach-Object { $_ }) @($deferred) '[^:]+' $TestsSource $TestsTarget
foreach ($object in Get-Registered $TestsTarget) {
    if (@($own) + @($checks.Keys) -cnotcontains $object) { Write-Red "(11) зайвий об'єкт у копії тестів: $object" }
}

Write-Output "порушень: $script:violations"
exit ($script:violations ? 1 : 0)
