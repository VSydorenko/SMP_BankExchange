#Requires -Version 7
<#
Перевірка ідентичності спільного ядра рішення 1С у кількох редакціях (вихідники Designer XML).

Джерело — скіл v8storagekit:1c-shared-core плагіна v8storagekit (скрипт у його теці scripts/). Копії в
репозиторіях (для CI) не редагувати: правити в скілі плагіна й копіювати заново.

Перелік (-List) — текстовий файл, рядок на перевірку: <перевірка> <шлях відносно кореня редакції> [аргумент].
Порожні рядки й рядки з # пропускаються. Перевірки:
  uuid      — UUID кореневого об'єкта XML однаковий в усіх редакціях;
  bytes     — файл побайтово однаковий в усіх редакціях; для *.xml — після канонізації платформи (Get-CanonicalXml):
              оголошення xmlns кореня порівнюються лише для вживаних префіксів; невживані ігноруються; ряди сусідніх
              <v8:Type> — як множина; *.xml, що не є коректним UTF-8, — побайтово;
  function  — текст процедури чи функції <аргумент> побайтово однаковий: коментарі й директиви над
              оголошенням і тіло до КонецПроцедуры/КонецФункции;
  child     — UUID дочірнього елемента (реквізит, ресурс) з іменем <аргумент> однаковий в усіх редакціях;
  borrowed  — ExtendedConfigurationObject запозиченого об'єкта кожної редакції дорівнює UUID того самого
              об'єкта в базовій конфігурації цієї редакції (-Bases, у порядку -Editions).

Запуск:
  pwsh -NoProfile -File check-core-identity.ps1 -List <перелік> -Editions <корінь1>,<корінь2>[,...] [-Bases <база1>,<база2>]
Корінь редакції — тека вихідників розширення (cfe/src); база — тека вихідників базової конфігурації (cf/src).
Кожна редакція порівнюється з першою.

Код виходу: 0 — розбіжностей немає; 1 — є розбіжності; 2 — помилка виклику чи переліку.
Контроль, що перевірка вміє впасти: копія дерева редакції з одним зміненим байтом у файлі з переліку дає 1.
#>
param(
    [string]$List = '',
    [string[]]$Editions = @(),
    [string[]]$Bases = @()
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false, $true)

function Stop-Call([string]$Message) {
    [Console]::Error.WriteLine("check-core-identity: ERROR $Message")
    exit 2
}

# -Editions a,b з pwsh -File приходить одним рядком: ділимо самі.
function Split-Arg([string[]]$Values) {
    , [string[]]@($Values | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}

$editions = Split-Arg $Editions
$bases = Split-Arg $Bases
if ($List -eq '' -or -not (Test-Path -LiteralPath $List -PathType Leaf)) { Stop-Call "перелік не знайдено: '$List'" }
if ($editions.Count -lt 2) { Stop-Call 'потрібно щонайменше дві редакції в -Editions' }
foreach ($e in $editions) { if (-not (Test-Path -LiteralPath $e -PathType Container)) { Stop-Call "корінь редакції не знайдено: '$e'" } }
if ($bases.Count -gt 0 -and $bases.Count -ne $editions.Count) { Stop-Call '-Bases має стільки ж тек, скільки -Editions, у тому самому порядку' }

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path, $Utf8) }

# Канонічний вигляд XML для перевірки bytes: платформа при вивантаженні довільно впорядковує те, що не змінює змісту.
#  1) оголошення xmlns кореня порівнюються лише для вживаних префіксів; невживані ігноруються. Набір і порядок
#     оголошень платформа визначає за вмістом форми, тож вони йдуть одним рядом одразу за ім'ям кореня: default xmlns
#     (завжди), далі вживані xmlns:<p> з URI, відсортовані за префіксом. Вживаний — «p:» будь-де в решті файлу (ім'я
#     елемента чи атрибута, значення, текст), ліворуч не літера, цифра, «_», «.» чи «-»; хибний збіг дає лише зайву
#     розбіжність. Оголошення на вкладених елементах — побайтово;
#  2) ряд сусідніх елементів <v8:Type> (між ними лише пробіли — тож один батьківський елемент) порівнюється як множина:
#     елементи сортуються, роздільники ряду лишаються з першого входження.
# Усе інше — побайтово, у тому числі BOM, кінці рядків і порядок решти елементів.
function Get-CanonicalXml([string]$Text) {
    # Корінь розбирається по атрибутах (ім'я = значення в "…" чи '…'): оголошенням є лише атрибут з ім'ям xmlns чи
    # xmlns:<p>, а не текст «xmlns:…=» усередині значення іншого атрибута; «>» у значенні не обриває тег.
    $attrRx = '\s+([^\s=/>]+)\s*=\s*(?:"([^"]*)"|''([^'']*)'')'
    # Лише перший тег документа: корінь, який не розібрано, не підміняється вкладеним елементом (там — побайтово).
    $first = [regex]::Match($Text, '<(?![?!])')
    $root = [regex]::new('\G<(?![?!])([^>\s/]+)((?:' + $attrRx + ')*)\s*/?>').Match($Text, [Math]::Max(0, $first.Index))
    if ($first.Success -and $root.Success) {
        $decls = @([regex]::Matches($root.Groups[2].Value, $attrRx) | Where-Object { $_.Groups[1].Value -match '^xmlns(?::[\w.-]+)?$' })
        $bare = $root.Value
        foreach ($d in ($decls | Sort-Object Index -Descending)) {
            $at = $root.Groups[2].Index - $root.Index + $d.Index
            $bare = $bare.Remove($at, $d.Length)
        }
        $rest = $Text.Substring(0, $root.Index) + $bare + $Text.Substring($root.Index + $root.Length)
        $keys = [System.Collections.Generic.List[string]]::new()
        $texts = [System.Collections.Generic.List[string]]::new()
        foreach ($d in $decls) {
            $name = $d.Groups[1].Value
            $p = if ($name -eq 'xmlns') { $null } else { $name.Substring(6) }
            $uri = if ($d.Groups[2].Success) { $d.Groups[2].Value } else { $d.Groups[3].Value }
            if ($null -ne $p -and -not [regex]::IsMatch($rest, '(?<![\p{L}\p{N}_.-])' + [regex]::Escape($p) + ':')) { continue }
            $keys.Add($(if ($null -eq $p) { '' } else { $p }))
            $texts.Add($(if ($null -eq $p) { " xmlns=`"$uri`"" } else { " xmlns:$p=`"$uri`"" }))
        }
        $k = $keys.ToArray(); $t = $texts.ToArray()
        [Array]::Sort($k, $t, [System.StringComparer]::Ordinal)
        $name = $root.Groups[1].Value
        $tag = '<' + $name + ($t -join '') + $bare.Substring(1 + $name.Length)
        $Text = $Text.Substring(0, $root.Index) + $tag + $Text.Substring($root.Index + $root.Length)
    }
    $run = [regex]::new('<v8:Type>[^<]*</v8:Type>(?:\s*<v8:Type>[^<]*</v8:Type>)+')
    $Text = $run.Replace($Text, {
            param($m)
            $items = [regex]::Matches($m.Value, '<v8:Type>[^<]*</v8:Type>') | ForEach-Object { $_.Value }
            # @(): за одного роздільника конвеєр дав би рядок, і $seps[0] став би його першим символом.
            $seps = @([regex]::Matches($m.Value, '</v8:Type>(\s*)<v8:Type>') | ForEach-Object { $_.Groups[1].Value })
            $sorted = [string[]]@($items)
            [Array]::Sort($sorted, [System.StringComparer]::Ordinal)
            $sb = [System.Text.StringBuilder]::new($sorted[0])
            for ($i = 1; $i -lt $sorted.Count; $i++) { [void]$sb.Append($seps[$i - 1]).Append($sorted[$i]) }
            $sb.ToString()
        })
    $Text
}

function Get-FileHashText([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($Path.EndsWith('.xml', [StringComparison]::OrdinalIgnoreCase)) {
        # GetString не відкидає BOM (на відміну від ReadAllText): його наявність теж порівнюється. Файл, що не є
        # коректним UTF-8, канонізувати нічим — він порівнюється побайтово (однакові байти дають OK, а не DIFF).
        $text = try { $Utf8.GetString($bytes) } catch [System.Text.DecoderFallbackException] { $null }
        if ($null -ne $text) { $bytes = $Utf8.GetBytes((Get-CanonicalXml $text)) }
    }
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes))
}

function Get-RootUuid([string]$Path) {
    $m = [regex]::Match((Read-Text $Path), '<MetaDataObject[^>]*>\s*<\w+ uuid="([0-9a-f-]{36})"')
    if (-not $m.Success) { throw "немає uuid кореневого елемента: $Path" }
    $m.Groups[1].Value
}

function Get-ChildUuid([string]$Path, [string]$Name) {
    $m = [regex]::Match((Read-Text $Path), '<\w+ uuid="([0-9a-f-]{36})">\s*<Properties>\s*<Name>' + [regex]::Escape($Name) + '</Name>')
    if (-not $m.Success) { throw "немає елемента ${Name}: $Path" }
    $m.Groups[1].Value
}

function Get-ExtendedUuid([string]$Path) {
    $m = [regex]::Match((Read-Text $Path), '<ExtendedConfigurationObject>([0-9a-f-]{36})</ExtendedConfigurationObject>')
    if (-not $m.Success) { throw "немає ExtendedConfigurationObject: $Path" }
    $m.Groups[1].Value
}

# Текст методу: рядки разом із CR, тож порівняння рядків тут — порівняння байтів UTF-8.
function Get-MethodText([string]$Path, [string]$Name) {
    $lines = (Read-Text $Path) -split "`n"
    $head = [regex]::new('^\s*(?:Асинх\s+)?(?:Процедура|Функция)\s+' + [regex]::Escape($Name) + '\s*\(', 'IgnoreCase')
    $starts = @(for ($i = 0; $i -lt $lines.Count; $i++) { if ($head.IsMatch($lines[$i])) { $i } })
    if ($starts.Count -ne 1) { throw "метод $Name знайдено $($starts.Count) раз: $Path" }
    $begin = $starts[0]
    while ($begin -gt 0 -and $lines[$begin - 1] -match '^\s*(//|&)') { $begin-- }
    $end = $starts[0]
    $tail = [regex]::new('^\s*(?:КонецПроцедуры|КонецФункции)\b', 'IgnoreCase')
    while (-not $tail.IsMatch($lines[$end])) {
        $end++
        if ($end -ge $lines.Count) { throw "немає кінця методу ${Name}: $Path" }
    }
    $lines[$begin..$end] -join "`n"
}

function Get-Value([string]$Kind, [string]$Root, [string]$Rel, [string]$Arg) {
    $path = Join-Path $Root $Rel
    switch ($Kind) {
        'uuid' { Get-RootUuid $path }
        'bytes' { Get-FileHashText $path }
        'function' { Get-MethodText $path $Arg }
        'child' { Get-ChildUuid $path $Arg }
    }
}

$known = @('uuid', 'bytes', 'function', 'child', 'borrowed')
$checked = 0; $diffs = 0
foreach ($raw in [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $List).ProviderPath, $Utf8)) {
    $line = $raw.Trim()
    if ($line -eq '' -or $line.StartsWith('#')) { continue }
    $parts = @($line -split '\s+')
    $kind = $parts[0]
    if ($known -notcontains $kind -or $parts.Count -lt 2) { Stop-Call "невідома перевірка чи неповний рядок переліку: $raw" }
    $rel = $parts[1]
    $arg = if ($parts.Count -gt 2) { $parts[2] } else { '' }
    if ($kind -in 'function', 'child' -and $arg -eq '') { Stop-Call "перевірці $kind потрібне ім'я: $raw" }
    if ($kind -eq 'borrowed' -and $bases.Count -eq 0) { Stop-Call "перевірці borrowed потрібні -Bases: $raw" }
    $checked++
    try {
        if ($kind -eq 'borrowed') {
            $pairs = for ($i = 0; $i -lt $editions.Count; $i++) {
                $ext = Get-ExtendedUuid (Join-Path $editions[$i] $rel)
                $own = Get-RootUuid (Join-Path $bases[$i] $rel)
                [pscustomobject]@{ Ok = ($ext -eq $own); Text = "$ext / $own" }
            }
            $ok = -not ($pairs | Where-Object { -not $_.Ok })
            $detail = ($pairs | ForEach-Object { $_.Text }) -join '; '
        } else {
            $values = @($editions | ForEach-Object { Get-Value $kind $_ $rel $arg })
            $ok = -not ($values | Select-Object -Skip 1 | Where-Object { $_ -cne $values[0] })
            $detail = if ($kind -in 'uuid', 'child') { $values -join ' / ' } elseif ($kind -eq 'function') { $arg } else { 'sha256' }
        }
    } catch {
        $ok = $false
        $detail = $_.Exception.Message
    }
    if (-not $ok) { $diffs++ }
    Write-Output ("{0} {1,-9} {2}  [{3}]" -f $(if ($ok) { 'OK  ' } else { 'DIFF' }), $kind, $rel, $detail)
}
Write-Output "перевірок: $checked, розбіжностей: $diffs"
if ($diffs -gt 0) { exit 1 } else { exit 0 }
