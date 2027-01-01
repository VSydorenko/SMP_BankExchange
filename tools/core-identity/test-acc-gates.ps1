#Requires -Version 7
<#
Контролі гейтів редакції бухгалтерії (check-acc-identity.ps1, Test-DataComposition.ps1): кожен мусить уміти впасти -
на свіжій копії 0, після однієї зміни 1, і кожен із названої кількості червоних рядків (типово один) називає порушення.
Код виходу: 0 - усі пройшли; 1 - якийсь ні; 2 - збій самого прогону.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false)
trap { [Console]::Error.WriteLine("test-acc-gates: ERROR $($_.Exception.Message)"); exit 2 }

$identity = Join-Path $PSScriptRoot 'check-acc-identity.ps1'
$data = Join-Path $PSScriptRoot '../acc-data-composition/Test-DataComposition.ps1'
$repo = Join-Path $PSScriptRoot '../..'
$module = 'CommonModules/СМП_Банки/Ext/Module.bsl'
$line = "bytes $module"
$deferred = "$line | E-0: контроль"
$catalog = 'Catalog.СМП_УчетныеЗаписиБанков'
$role = 'ДобавлениеИзменениеДанныхБухгалтерии'
$tokens = 'InformationRegister.СМП_ДанныеАутентификации'
$registration = "<Role>$role</Role>"
$work = Join-Path ([System.IO.Path]::GetTempPath()) "acc-gates-$PID-$([System.Guid]::NewGuid().ToString('N'))"

function Invoke-Gate([string]$Gate, [string]$Dir) {
    $out = if ($Gate -eq 'data') { & pwsh -NoProfile -File $data -Tree "$Dir/src" 2>&1 } else {
        $source = if (Test-Path -LiteralPath "$Dir/smb-tests") { @('-TestsSource', "$Dir/smb-tests") }
        & pwsh -NoProfile -File $identity -Target "$Dir/src" -Pending "$Dir/pending.txt" -TestsTarget "$Dir/tests" -TestsSkip "$Dir/skip.txt" @source 2>&1
    }
    @{ Code = $LASTEXITCODE; Lines = @($out | ForEach-Object { "$_" }) }
}
function Edit-Text([string]$Path, [string]$Old, [string]$New) {
    $text = [System.IO.File]::ReadAllText($Path)
    if (-not $text.Contains($Old)) { throw "у $Path немає $Old" }
    [System.IO.File]::WriteAllText($Path, $text.Replace($Old, $New), $Utf8)
}
function Add-Text([string]$Path, [string]$Text) { [System.IO.File]::AppendAllText($Path, $Text, $Utf8) }
# Законно відкладений рядок: файлу в копії немає, причина є. Свій, бо перелік відкладеного з часом спорожніє.
function Set-Deferred([string]$Dir) { Remove-Item -LiteralPath "$Dir/src/$module"; Add-Text "$Dir/pending.txt" "`n$deferred`n" }
function Edit-Xml([string]$Path, [scriptblock]$Change) {
    $xml = [System.Xml.XmlDocument]::new()
    $xml.Load($Path)
    & $Change $xml
    $xml.Save($Path)
}
# Rights.xml ролі: ознака прав на нові об'єкти або запис із правом Read на об'єкт, якого в ролі ще немає.
function Edit-Role([string]$Dir, [string]$Role, [string]$Object, [string]$ForNew = 'false') {
    Edit-Xml "$Dir/src/Roles/$Role/Ext/Rights.xml" { param($xml)
        $xml.Rights.setForNewObjects = $ForNew
        if ($Object) {
            $node = $xml.DocumentElement.AppendChild($xml.CreateElement('object', $xml.DocumentElement.NamespaceURI))
            $node.InnerXml = "<name>$Object</name><right><name>Read</name><value>true</value></right>"
        }
    }
}

# Ідентичність: назва, фрагмент червоного рядка, зміна.
$identityRows = @(
    @("(1) обов'язкового файлу немає", "(1) файлу чи елемента немає: DIFF bytes     $module", { param($d) Remove-Item -LiteralPath "$d/src/$module" }),
    @('(2) інший байт', "(2) байт чи UUID інший: DIFF bytes     $module", { param($d) Add-Text "$d/src/$module" ' ' }),
    @('(3) відкладеного немає (префікс наявного)', '(3) відкладеного в переліку немає', { param($d) Add-Text "$d/pending.txt" "`nuuid CommonModules/СМП_Банки | E-0: контроль`n" }),
    @('(4) відкладений файл уже є', "(4) відкладений файл уже є в копії: $line", { param($d) Add-Text "$d/pending.txt" "`n$deferred`n" }),
    @("(6) об'єкта немає в ChildObjects", "(6) об'єкта немає в ChildObjects файлу Configuration.xml: CommonModule.СМП_Банки", { param($d)
        Edit-Text "$d/src/Configuration.xml" '<CommonModule>СМП_Банки</CommonModule>' '' }),
    @('(11) зайвий файл копії', '(11) зайвий файл у копії: CommonModules/СМП_Банки/Ext/Зайвий.bsl', { param($d) Add-Text "$d/src/CommonModules/СМП_Банки/Ext/Зайвий.bsl" '' })
)
# Склад, реквізит довідника: реквізит, що червоне, зміна.
$attributeRows = @(
    @('Логин', 'інший UUID', { param($a) $a.uuid = '00000000-0000-0000-0000-000000000000' }),
    @('Логин', 'інший тип', { param($a) $a.Properties.Type.FirstChild.InnerText = 'xs:boolean' }),
    @('Логин', 'реквізит зник', { param($a) [void]$a.ParentNode.RemoveChild($a) }),
    @('Токен', 'без режиму пароля', { param($a) $a.Properties.PasswordMode = 'false' }),
    @('Пароль', 'без режиму пароля', { param($a) $a.Properties.PasswordMode = 'false' }),
    @('Токен', 'в повнотекстовому пошуку', { param($a) $a.Properties.FullTextSearch = 'Use' }),
    @('Пароль', 'в повнотекстовому пошуку', { param($a) $a.Properties.FullTextSearch = 'Use' })
)
# Склад, ролі: назва, фрагмент червоного рядка, зміна.
$roleRows = @(
    @('Read на довідник', "роль ${role}: має права на $catalog [Read]", { param($d) Edit-Role $d $role $catalog }),
    @('Read на регістр токенів', "роль ${role}: має права на $tokens [Read]", { param($d) Edit-Role $d $role $tokens }),
    @('інша роль складу з Read на регістр токенів', "роль Третя: має права на $tokens [Read]", { param($d)
        Copy-Item -LiteralPath "$d/src/Roles/$role" -Destination "$d/src/Roles/Третя" -Recurse
        Edit-Role $d 'Третя' $tokens
        Edit-Text "$d/src/Configuration.xml" $registration "$registration<Role>Третя</Role>" }),
    @('прибрано зі складу, файли лишились', "роль ${role}: немає в складі", { param($d) Edit-Text "$d/src/Configuration.xml" $registration '' }),
    @("права на нові об'єкти", "роль ${role}: дає права на нові об'єкти", { param($d) Edit-Role $d $role '' 'true' }),
    @('курсор не прочитано', "роль ${role}: не прочитано Read на InformationRegister.СМП_НомерПоследнейТранзакции", { param($d)
        Edit-Text "$d/src/Roles/$role/Ext/Rights.xml" 'InformationRegister.СМП_НомерПоследнейТранзакции<' 'InformationRegister.Інший<' }),
    @('регістр токенів перейменовано', "${tokens}: об'єкта немає в складі", { param($d)
        $old = 'СМП_ДанныеАутентификации'
        Edit-Text "$d/src/Configuration.xml" "<InformationRegister>$old<" "<InformationRegister>${old}2<"
        Rename-Item -LiteralPath "$d/src/InformationRegisters/$old.xml" -NewName "${old}2.xml" })
)

# Red - фрагмент кожного червоного рядка після зміни.
$cases = @(
    foreach ($row in $identityRows) { @{ Name = $row[0]; Red = $row[1]; Mutate = $row[2] } }
    @{ Name = '(5) відкладене ядро без блоку в причині'; Red = "(5) відкладене без причини: $line"
        Setup = { param($d) Set-Deferred $d }; Mutate = { param($d) Edit-Text "$d/pending.txt" $deferred "$line | потім: колись" } }
    # Той самий рядок двічі: фільтр прибирає одну перевірку, а відкладених на два більше.
    @{ Name = '(7) перевірок не стільки'; Red = '(7) виконано перевірок'
        Setup = { param($d) Set-Deferred $d }; Mutate = { param($d) Add-Text "$d/pending.txt" "`n$deferred`n" } }
    # Два рядки (1) - uuid і bytes нового об'єкта - і (6).
    @{ Name = "тести: новий об'єкт SMB, якого в копії немає"; Red = 'СМП_Новий'; Reds = 3
        Setup = { param($d) Copy-Item -LiteralPath "$repo/SMP_BankExchange_SMB/tests/src" -Destination "$d/smb-tests" -Recurse }
        Mutate = { param($d)
            Add-Text "$d/smb-tests/CommonModules/СМП_Новий.xml" "<MetaDataObject><CommonModule uuid=`"00000000-0000-0000-0000-000000000001`"/></MetaDataObject>"
            Edit-Text "$d/smb-tests/Configuration.xml" '<Language>' '<CommonModule>СМП_Новий</CommonModule><Language>' } }
    @{ Name = "тести: об'єкта в SMB вже немає, а в копії є"; Red = "(11) зайвий об'єкт у копії тестів: CommonModule.СМП_ТестыВызовПродукта"
        Setup = { param($d) Copy-Item -LiteralPath "$repo/SMP_BankExchange_SMB/tests/src" -Destination "$d/smb-tests" -Recurse }
        Mutate = { param($d) Edit-Text "$d/smb-tests/Configuration.xml" '<CommonModule>СМП_ТестыВызовПродукта</CommonModule>' '' } }
    foreach ($row in $attributeRows) {
        $name, $what, $change = $row
        @{ Gate = 'data'; Name = "склад: $name, $what"; Red = "$catalog.${name}: $what"
            Mutate = { param($d) Edit-Xml "$d/src/Catalogs/СМП_УчетныеЗаписиБанков.xml" { param($xml)
                $found = @($xml.MetaDataObject.Catalog.ChildObjects.Attribute | Where-Object { $_.Properties.Name -ceq $name })
                if ($found.Count -ne 1) { throw "реквізит $name знайдено $($found.Count) раз" }
                & $change $found[0]
            } }.GetNewClosure() }
    }
    foreach ($row in $roleRows) { @{ Gate = 'data'; Name = "роль: $($row[0])"; Red = $row[1]; Mutate = $row[2] } }
)

$failed = 0
$n = 0
try {
    foreach ($case in $cases) {
        $dir = Join-Path $work (++$n)
        [void][System.IO.Directory]::CreateDirectory($dir)
        Copy-Item -LiteralPath "$repo/SMP_BankExchange_ACC/cfe/src" -Destination "$dir/src" -Recurse
        Copy-Item -LiteralPath "$repo/SMP_BankExchange_ACC/tests/src" -Destination "$dir/tests" -Recurse
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'acc-pending.txt') -Destination "$dir/pending.txt"
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'acc-tests-skip.txt') -Destination "$dir/skip.txt"
        if ($case.Setup) { & $case.Setup $dir }
        $before = Invoke-Gate $case.Gate $dir
        & $case.Mutate $dir
        $after = Invoke-Gate $case.Gate $dir
        $red = @($after.Lines | Where-Object { $_.StartsWith('ЧЕРВОНЕ ') })
        $count = $case.Reds ?? 1

        if ($before.Code -eq 0 -and $after.Code -eq 1 -and $red.Count -eq $count -and @($red | Where-Object { $_.Contains($case.Red) }).Count -eq $count) {
            Write-Output "OK    $($case.Name): 0 → 1  $($red[0])"
        } else {
            $failed++
            Write-Output "FAIL  $($case.Name): коди $($before.Code) → $($after.Code), червоних $($red.Count), очікувано $count «$($case.Red)»"
            ($before.Lines + $after.Lines) | Select-Object -Last 15 | ForEach-Object { Write-Output "      $_" }
        }
    }
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
Write-Output "контролів: $($cases.Count), не пройшли: $failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
