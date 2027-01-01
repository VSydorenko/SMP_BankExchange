#requires -Version 7
<#
Порівнює об'єкти й реквізити, що зберігають дані клієнта (baseline.json), з деревом розширення ACC.
Дані тримаються на UUID і типі, а не на імені; втрату платформа не показує (спека ACC, розділ 6).
Зелене: UUID і тип ті самі; нове ім'я й довший рядок дозволено, їх надруковано.
Червоне: зник, інший UUID, інший тип, коротший рядок. Перехід між обмеженим і необмеженим (0) рядком — інший тип.
Реквізити облікового запису Токен і Пароль ще мусять мати режим пароля й не входити в повнотекстовий пошук.
Жодна роль, крім ПолныеПрава, не має прав ні на довідник облікових записів, ні на регістр токенів і не дає прав на нові об'єкти (setForNewObjects).
Код виходу: 0 — зелене, 1 — червоне.
baseline.json — склад, який стоїть у клієнтів. З дерева його не перегенеровувати: перевірка втратить зміст.
#>
param(
    [string]$Tree = (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/cfe/src'),
    [string]$Baseline = (Join-Path $PSScriptRoot 'baseline.json')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$folders = @{ Catalog = 'Catalogs'; InformationRegister = 'InformationRegisters'; Enum = 'Enums' }
$red = [System.Collections.Generic.List[string]]::new()
$notes = [System.Collections.Generic.List[string]]::new()

function Read-Xml([string]$Path) {
    $doc = [System.Xml.XmlDocument]::new()
    $doc.Load($Path)
    $doc
}
function Get-Child($Node, [string]$Name) {
    if ($null -eq $Node) { return $null }
    foreach ($c in $Node.ChildNodes) { if ($c.LocalName -ceq $Name) { return $c } }
}
function Get-Text($Node, [string]$Name) {
    $c = Get-Child $Node $Name
    if ($null -eq $c) { $null } else { $c.InnerText }
}
function Get-TypeSet($TypeNode, $OwnRefs) {
    if ($null -eq $TypeNode) { return , @() }
    $set = foreach ($c in $TypeNode.ChildNodes) {
        if ($c.NodeType -ne 'Element') { continue }
        if ($c.LocalName -ceq 'Type') {
            $name = $c.InnerText -replace '^cfg:', ''
            # посилання на власний об'єкт — за UUID: його перейменування даних не чіпає
            if ($OwnRefs.ContainsKey($name)) { ($name -split '\.')[0] + '#' + $OwnRefs[$name] } else { $name }
        } elseif ($c.LocalName -clike '*Qualifiers') {
            foreach ($q in $c.ChildNodes) { if ($q.NodeType -eq 'Element') { "$($c.LocalName).$($q.LocalName)=$($q.InnerText)" } }
        } else { "$($c.LocalName)=$($c.InnerText)" }
    }
    , @($set)
}
# '' — той самий тип; 'longer: …' — довший рядок; інакше — опис порушення
function Compare-TypeSet([string[]]$Old, [string[]]$New) {
    $key = 'StringQualifiers.Length='
    $restOld = @($Old | Where-Object { -not $_.StartsWith($key) } | Sort-Object -CaseSensitive) -join '; '
    $restNew = @($New | Where-Object { -not $_.StartsWith($key) } | Sort-Object -CaseSensitive) -join '; '
    if ($restOld -cne $restNew) { return "інший тип: було [$restOld], стало [$restNew]" }
    $a = @($Old | Where-Object { $_.StartsWith($key) }); $b = @($New | Where-Object { $_.StartsWith($key) })
    if (($a -join ';') -ceq ($b -join ';')) { return '' }
    if ($a.Count -ne 1 -or $b.Count -ne 1) { return "інший тип: довжина рядка [$a] і [$b]" }
    $x = [int]$a[0].Substring($key.Length); $y = [int]$b[0].Substring($key.Length)
    if ($x -eq 0 -or $y -eq 0) { return "інший тип: довжина рядка $x -> $y (0 — необмежений)" }
    if ($y -lt $x) { return "коротший рядок: $x -> $y" }
    "longer: $x -> $y"
}

$base = Get-Content -Raw -Encoding utf8 $Baseline | ConvertFrom-Json -AsHashtable
$root = (Resolve-Path $Tree).Path

# Об'єкт у складі, лише якщо його названо в Configuration.xml: самого файлу замало.
$registered = Get-Child (Get-Child (Read-Xml (Join-Path $root 'Configuration.xml')).DocumentElement 'Configuration') 'ChildObjects'
$objects = @{}; $ownRefs = @{}; $byName = @{}
foreach ($c in $registered.ChildNodes) {
    if ($c.NodeType -ne 'Element' -or -not $folders.ContainsKey($c.LocalName)) { continue }
    $node = Get-Child (Read-Xml ([IO.Path]::Combine($root, $folders[$c.LocalName], $c.InnerText + '.xml'))).DocumentElement $c.LocalName
    $objects[$node.GetAttribute('uuid')] = $node
    $byName["$($c.LocalName).$($c.InnerText)"] = $node
    if ($null -eq (Get-Child (Get-Child $node 'Properties') 'ObjectBelonging')) { $ownRefs["$($c.LocalName)Ref.$($c.InnerText)"] = $node.GetAttribute('uuid') }
}

$checked = 0
$secrets = 0
foreach ($o in $base.objects) {
    $label = "$($o.kind).$($o.name)"
    $checked++
    $node = $objects[$o.uuid]
    if ($null -eq $node -or $node.LocalName -cne $o.kind) {
        if ($byName.ContainsKey($label)) { $red.Add("${label}: інший UUID: було $($o.uuid), стало $($byName[$label].GetAttribute('uuid'))") }
        else { $red.Add("${label}: об'єкт зник ($($o.uuid))") }
        continue
    }
    $props = Get-Child $node 'Properties'
    $name = Get-Text $props 'Name'
    if ($name -cne $o.name) { $notes.Add("${label}: нове ім'я $name") }
    if ($o.ContainsKey('extends')) {
        $ext = Get-Text $props 'ExtendedConfigurationObject'
        if ($ext -cne $o.extends) { $red.Add("${label}: інший UUID розширюваного об'єкта: було $($o.extends), стало $ext") }
    }
    if ($o.ContainsKey('properties')) {
        foreach ($p in $o.properties.Keys) {
            $old = $o.properties[$p]; $new = Get-Text $props $p
            if ($old -ceq $new) { continue }
            if ($p -clike '*Length' -and $p -cne 'CodeAllowedLength' -and $null -ne $new) {
                if ([int]$new -gt [int]$old) { $notes.Add("$label.${p}: довший рядок $old -> $new") }
                else { $red.Add("$label.${p}: коротший рядок: $old -> $new") }
            } else { $red.Add("$label.${p}: інший тип: було $old, стало $new") }
        }
    }
    $members = @((Get-Child $node 'ChildObjects').ChildNodes | Where-Object { $_.NodeType -eq 'Element' -and $_.HasAttribute('uuid') })
    foreach ($m in $o.members) {
        $path = "$label.$($m.name)"
        $checked++
        $found = @($members | Where-Object { $_.GetAttribute('uuid') -ceq $m.uuid })
        if ($found.Count -eq 0) {
            $same = @($members | Where-Object { (Get-Text (Get-Child $_ 'Properties') 'Name') -ceq $m.name })
            if ($same.Count) { $red.Add("${path}: інший UUID: було $($m.uuid), стало $($same[0].GetAttribute('uuid'))") }
            else { $red.Add("${path}: реквізит зник ($($m.uuid))") }
            continue
        }
        $mp = Get-Child $found[0] 'Properties'
        $name = Get-Text $mp 'Name'
        if ($name -cne $m.name) { $notes.Add("${path}: нове ім'я $name") }
        if ($found[0].LocalName -cne $m.kind) { $red.Add("${path}: інший вид: було $($m.kind), стало $($found[0].LocalName)"); continue }
        if ($o.name -ceq 'СМП_УчетныеЗаписиБанков' -and $m.name -cin 'Токен', 'Пароль') {
            if ((Get-Text $mp 'PasswordMode') -cne 'true') { $red.Add("${path}: без режиму пароля") }
            if ((Get-Text $mp 'FullTextSearch') -cne 'DontUse') { $red.Add("${path}: в повнотекстовому пошуку") }
            $secrets += 2
        }
        if (-not $m.ContainsKey('type')) { continue }
        $verdict = Compare-TypeSet $m.type (Get-TypeSet (Get-Child $mp 'Type') $ownRefs)
        if ($verdict.StartsWith('longer: ')) { $notes.Add("${path}: довший рядок $($verdict.Substring(8))") }
        elseif ($verdict) { $red.Add("${path}: $verdict") }
    }
}

# Режим пароля ховає значення лише на картці: запит під правом Read його повертає. Тому жодна роль складу, крім повних прав,
# не має прав на ці об'єкти та їх вкладені елементи. Прочитане право на курсор доводить, що права взагалі читаються.
function Get-Granted($Rights, [string]$Object) {
    foreach ($o in $Rights.ChildNodes) {
        if ($o.LocalName -cne 'object' -or -not "$(Get-Text $o 'name').".StartsWith("$Object.", 'Ordinal')) { continue }
        $nested = (Get-Text $o 'name').Substring($Object.Length)
        foreach ($r in $o.ChildNodes) { if ($r.LocalName -ceq 'right' -and (Get-Text $r 'value') -cne 'false') { (Get-Text $r 'name') + $nested } }
    }
}
$ordinary = 'ДобавлениеИзменениеДанныхБухгалтерии'
$cursor = 'InformationRegister.СМП_НомерПоследнейТранзакции'
$closed = 'Catalog.СМП_УчетныеЗаписиБанков', 'InformationRegister.СМП_ДанныеАутентификации'
foreach ($name in $closed) { if (-not $byName.ContainsKey($name)) { $red.Add("${name}: об'єкта немає в складі, права ролей на нього не перевірено") } }
$roles = @($registered.ChildNodes | Where-Object { $_.LocalName -ceq 'Role' -and $_.InnerText -cne 'ПолныеПрава' } | ForEach-Object InnerText)
if ($roles -cnotcontains $ordinary) { $red.Add("роль ${ordinary}: немає в складі") }
foreach ($role in $roles) {
    $rights = (Read-Xml ([IO.Path]::Combine($root, 'Roles', $role, 'Ext', 'Rights.xml'))).DocumentElement
    if ((Get-Text $rights 'setForNewObjects') -cne 'false') { $red.Add("роль ${role}: дає права на нові об'єкти") }
    foreach ($name in $closed) {
        $granted = @(Get-Granted $rights $name)
        if ($granted.Count) { $red.Add("роль ${role}: має права на $name [$($granted -join ', ')], а не мусить жодного") }
    }
    if ($role -ceq $ordinary -and @(Get-Granted $rights $cursor) -cnotcontains 'Read') { $red.Add("роль ${role}: не прочитано Read на $cursor") }
}

if ($checked -eq 0) { $red.Add('базовий перелік порожній') }
if ($secrets -ne 4) { $red.Add("перевірок властивостей Токен і Пароль $secrets замість 4") }
$notes | ForEach-Object { "дозволено  $_" }
$red | ForEach-Object { "ЧЕРВОНЕ    $_" }
"Перевірено: $checked; властивостей секретів: $secrets; дозволених змін: $($notes.Count); ролей: $($roles.Count); порушень: $($red.Count)"
exit ($red.Count ? 1 : 0)
