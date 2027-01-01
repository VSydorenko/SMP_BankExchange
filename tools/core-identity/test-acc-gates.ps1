#Requires -Version 7
<#
Контролі гейтів редакції бухгалтерії (check-acc-identity.ps1 і Test-DataComposition.ps1): кожен мусить уміти впасти.
Кожен випадок бере свіжу копію вихідників ACC і переліків (відкладене, копії тестів, «не копіюється») у тимчасовій теці, дістає на ній 0, робить одну
зміну й мусить дістати 1 з єдиним червоним рядком, що називає саме це порушення.

Запуск: pwsh -NoProfile -File test-acc-gates.ps1
Код виходу: 0 — усі контролі пройшли; 1 — якийсь не пройшов; 2 — збій самого прогону.
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$Utf8 = [System.Text.UTF8Encoding]::new($false)
trap { [Console]::Error.WriteLine("test-acc-gates: ERROR $($_.Exception.Message)"); exit 2 }

$identity = Join-Path $PSScriptRoot 'check-acc-identity.ps1'
$data = Join-Path $PSScriptRoot '../acc-data-composition/Test-DataComposition.ps1'
$pendingList = Join-Path $PSScriptRoot 'acc-pending.txt'
$origin = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/cfe/src')).ProviderPath
$testsOrigin = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../SMP_BankExchange_ACC/tests/src')).ProviderPath
$testsList = Join-Path $PSScriptRoot 'acc-tests.txt'
$skipList = Join-Path $PSScriptRoot 'acc-tests-skip.txt'
$module = 'CommonModules/СМП_Банки/Ext/Module.bsl'
$testModule = 'CommonModules/СМП_ТестыВызовПродукта/Ext/Module.bsl'
$skipped = 'CommonModule.СМП_ТестыКонвейера'
$copied = 'CommonModule.СМП_ТестыВызовПродукта'
$line = "bytes $module"
$deferred = "$line | E-0: контроль"
$catalog = 'Catalog.СМП_УчетныеЗаписиБанков'
$role = 'ДобавлениеИзменениеДанныхБухгалтерии'
$tokens = 'InformationRegister.СМП_ДанныеАутентификации'
$work = Join-Path ([System.IO.Path]::GetTempPath()) "acc-gates-$PID-$([System.Guid]::NewGuid().ToString('N'))"

function Invoke-Gate([string]$Gate, [string]$Dir) {
    $out = if ($Gate -eq 'data') {
        & pwsh -NoProfile -File $data -Tree "$Dir/src" 2>&1
    } else {
        & pwsh -NoProfile -File $identity -Target "$Dir/src" -Pending "$Dir/pending.txt" -TestsTarget "$Dir/tests" `
            -TestsList "$Dir/tests.txt" -TestsSkip "$Dir/skip.txt" 2>&1
    }
    @{ Code = $LASTEXITCODE; Lines = @($out | ForEach-Object { "$_" }) }
}

function Remove-CoreModule([string]$Dir) { Remove-Item -LiteralPath "$Dir/src/$module" }

function Add-Line([string]$Path, [string[]]$Lines) {
    [System.IO.File]::WriteAllLines($Path, [string[]](@([System.IO.File]::ReadAllLines($Path, $Utf8)) + $Lines), $Utf8)
}

# Законно відкладений рядок: файлу в копії немає, причина є. Свій, бо перелік відкладеного з часом спорожніє.
function Set-Deferred([string]$Dir) { Remove-CoreModule $Dir; Add-Line "$Dir/pending.txt" $deferred }

function Edit-Attribute([string]$Dir, [string]$Name, [scriptblock]$Change) {
    $path = "$Dir/src/Catalogs/СМП_УчетныеЗаписиБанков.xml"
    $xml = [System.Xml.XmlDocument]::new()
    $xml.Load($path)
    $found = @($xml.MetaDataObject.Catalog.ChildObjects.Attribute | Where-Object { $_.Properties.Name -ceq $Name })
    if ($found.Count -ne 1) { throw "реквізит $Name знайдено $($found.Count) раз" }
    & $Change $found[0]
    $xml.Save($path)
}

# Міняє Rights.xml ролі: нова ознака прав на нові об'єкти або запис із правом Read на об'єкт, якого в ролі ще немає.
function Edit-Role([string]$Dir, [string]$Role, [string]$Object, [string]$ForNew = 'false') {
    $path = "$Dir/src/Roles/$Role/Ext/Rights.xml"
    $xml = [System.Xml.XmlDocument]::new()
    $xml.Load($path)
    $xml.Rights.setForNewObjects = $ForNew
    if ($Object) {
        $node = $xml.DocumentElement.AppendChild($xml.CreateElement('object', $xml.DocumentElement.NamespaceURI))
        $node.InnerXml = "<name>$Object</name><right><name>Read</name><value>true</value></right>"
    }
    $xml.Save($path)
}

function Edit-Registration([string]$Dir, [string]$Old, [string]$New) {
    $path = "$Dir/src/Configuration.xml"
    $text = [System.IO.File]::ReadAllText($path)
    if (-not $text.Contains($Old)) { throw "у складі немає $Old" }
    [System.IO.File]::WriteAllText($path, $text.Replace($Old, $New), $Utf8)
}

# Red — фрагмент єдиного червоного рядка після зміни.
$cases = @(
    @{ Name = "(1) обов'язкового файлу немає"; Red = "(1) файлу чи елемента немає: DIFF bytes     $module"
        Mutate = { param($d) Remove-CoreModule $d } }
    @{ Name = '(2) інший байт'; Red = "(2) байт чи UUID інший: DIFF bytes     $module"
        Mutate = { param($d) [System.IO.File]::AppendAllText("$d/src/$module", ' ', $Utf8) } }
    @{ Name = '(3) відкладеного рядка немає в переліку (лише префікс наявного)'; Red = '(3) відкладеного рядка в переліку немає'
        Mutate = { param($d) Add-Line "$d/pending.txt" 'uuid CommonModules/СМП_Банки | E-0: контроль' } }
    @{ Name = '(4) відкладений файл уже є'; Red = "(4) відкладений файл уже є в копії: $line"
        Mutate = { param($d) Add-Line "$d/pending.txt" "$line | E-0: контроль" } }
    @{ Name = '(5) відкладений рядок без причини'; Red = "(5) відкладений рядок без причини з назвою блоку: $line"
        Setup = { param($d) Set-Deferred $d }
        Mutate = { param($d)
            $path = "$d/pending.txt"
            [System.IO.File]::WriteAllText($path, [System.IO.File]::ReadAllText($path, $Utf8).Replace($deferred, $line), $Utf8) } }
    @{ Name = '(6) об''єкта немає в ChildObjects'; Red = "(6) об'єкта немає в ChildObjects файлу Configuration.xml: CommonModule.СМП_Банки"
        Mutate = { param($d)
            $path = "$d/src/Configuration.xml"
            $text = [System.IO.File]::ReadAllText($path).Replace('<CommonModule>СМП_Банки</CommonModule>', '')
            [System.IO.File]::WriteAllText($path, $text, $Utf8) } }
    # Той самий рядок двічі: фільтр прибирає одну перевірку, а відкладених рядків на два більше.
    @{ Name = '(7) перевірок не стільки'; Red = '(7) виконано перевірок'
        Setup = { param($d) Set-Deferred $d }
        Mutate = { param($d) Add-Line "$d/pending.txt" $deferred } }
    @{ Name = 'копія тестів: інший байт'; Red = "(2) байт чи UUID інший: DIFF bytes     $testModule"
        Mutate = { param($d) [System.IO.File]::AppendAllText("$d/tests/$testModule", ' ', $Utf8) } }
    @{ Name = '(8) об''єкт SMB поза обома переліками'; Red = "ні серед копій тестів, ні в «не копіюється» з причиною: $skipped"
        Mutate = { param($d)
            $path = "$d/skip.txt"
            $rest = @([System.IO.File]::ReadAllLines($path, $Utf8) | Where-Object { -not $_.StartsWith("$skipped ") })
            [System.IO.File]::WriteAllLines($path, [string[]]$rest, $Utf8) } }
    @{ Name = '(9) об''єкта з переліку в SMB немає'; Red = "(9) об'єкта немає в тестовому розширенні SMB: CommonModule.СМП_Немає"
        Mutate = { param($d) Add-Line "$d/skip.txt" 'CommonModule.СМП_Немає | контроль' } }
    @{ Name = '(10) об''єкт в обох переліках'; Red = "(10) об'єкт названо в переліках 2 рази: $copied"
        Mutate = { param($d) Add-Line "$d/skip.txt" "$copied | контроль" } }
    @{ Name = '(11) зайвий файл скопійованого об''єкта'; Red = '(11) зайвий файл у копії: CommonModules/СМП_ТестыВызовПродукта/Ext/Зайвий.bsl'
        Mutate = { param($d) [System.IO.File]::WriteAllText("$d/tests/CommonModules/СМП_ТестыВызовПродукта/Ext/Зайвий.bsl", '', $Utf8) } }
    @{ Name = '(12) об''єкт із «не копіюється» лежить у копії'; Red = "(12) об'єкт із «не копіюється» лежить у дереві копії: $skipped"
        Mutate = { param($d) [System.IO.File]::WriteAllText("$d/tests/CommonModules/СМП_ТестыКонвейера.xml", '', $Utf8) } }

    @{ Gate = 'data'; Name = 'склад: інший UUID'; Red = "$catalog.Логин: інший UUID"
        Mutate = { param($d) Edit-Attribute $d 'Логин' { param($a) $a.uuid = '00000000-0000-0000-0000-000000000000' } } }
    @{ Gate = 'data'; Name = 'склад: інший тип'; Red = "$catalog.Логин: інший тип"
        Mutate = { param($d) Edit-Attribute $d 'Логин' { param($a) $a.Properties.Type.FirstChild.InnerText = 'xs:boolean' } } }
    @{ Gate = 'data'; Name = 'склад: реквізит зник'; Red = "$catalog.Логин: реквізит зник"
        Mutate = { param($d) Edit-Attribute $d 'Логин' { param($a) [void]$a.ParentNode.RemoveChild($a) } } }
    @{ Gate = 'data'; Name = 'склад: Токен без режиму пароля'; Red = "$catalog.Токен: без режиму пароля"
        Mutate = { param($d) Edit-Attribute $d 'Токен' { param($a) $a.Properties.PasswordMode = 'false' } } }
    @{ Gate = 'data'; Name = 'склад: Пароль без режиму пароля'; Red = "$catalog.Пароль: без режиму пароля"
        Mutate = { param($d) Edit-Attribute $d 'Пароль' { param($a) $a.Properties.PasswordMode = 'false' } } }
    @{ Gate = 'data'; Name = 'склад: Токен у повнотекстовому пошуку'; Red = "$catalog.Токен: в повнотекстовому пошуку"
        Mutate = { param($d) Edit-Attribute $d 'Токен' { param($a) $a.Properties.FullTextSearch = 'Use' } } }
    @{ Gate = 'data'; Name = 'склад: Пароль у повнотекстовому пошуку'; Red = "$catalog.Пароль: в повнотекстовому пошуку"
        Mutate = { param($d) Edit-Attribute $d 'Пароль' { param($a) $a.Properties.FullTextSearch = 'Use' } } }
    @{ Gate = 'data'; Name = 'роль: Read на довідник'; Red = "роль ${role}: має права на $catalog [Read]"
        Mutate = { param($d) Edit-Role $d $role $catalog } }
    @{ Gate = 'data'; Name = 'роль: Read на регістр токенів'; Red = "роль ${role}: має права на $tokens [Read]"
        Mutate = { param($d) Edit-Role $d $role $tokens } }
    @{ Gate = 'data'; Name = 'роль: інша роль складу з Read на регістр токенів'; Red = "роль Третя: має права на $tokens [Read]"
        Mutate = { param($d)
            Copy-Item -LiteralPath "$d/src/Roles/$role" -Destination "$d/src/Roles/Третя" -Recurse
            Edit-Role $d 'Третя' $tokens
            Edit-Registration $d "<Role>$role</Role>" "<Role>$role</Role><Role>Третя</Role>" } }
    @{ Gate = 'data'; Name = 'роль: прибрано зі складу, файли лишились'; Red = "роль ${role}: немає в складі"
        Mutate = { param($d) Edit-Registration $d "<Role>$role</Role>" '' } }
    @{ Gate = 'data'; Name = 'роль: права на нові об''єкти'; Red = "роль ${role}: дає права на нові об'єкти"
        Mutate = { param($d) Edit-Role $d $role '' 'true' } }
    @{ Gate = 'data'; Name = 'роль: курсор не прочитано'; Red = "роль ${role}: не прочитано Read на InformationRegister.СМП_НомерПоследнейТранзакции"
        Mutate = { param($d)
            $path = "$d/src/Roles/$role/Ext/Rights.xml"
            $text = [System.IO.File]::ReadAllText($path).Replace('InformationRegister.СМП_НомерПоследнейТранзакции<', 'InformationRegister.Інший<')
            [System.IO.File]::WriteAllText($path, $text, $Utf8) } }
    @{ Gate = 'data'; Name = 'роль: регістр токенів перейменовано'; Red = "${tokens}: об'єкта немає в складі"
        Mutate = { param($d)
            $old = 'СМП_ДанныеАутентификации'
            Edit-Registration $d "<InformationRegister>$old<" "<InformationRegister>${old}2<"
            Rename-Item -LiteralPath "$d/src/InformationRegisters/$old.xml" -NewName "${old}2.xml" } }
)

$failed = 0
$n = 0
try {
    foreach ($case in $cases) {
        $n++
        $dir = Join-Path $work "$n"
        [void][System.IO.Directory]::CreateDirectory("$dir/src")
        Copy-Item -Path (Join-Path $origin '*') -Destination "$dir/src" -Recurse
        Copy-Item -LiteralPath $pendingList -Destination "$dir/pending.txt"
        Copy-Item -LiteralPath $testsOrigin -Destination "$dir/tests" -Recurse
        Copy-Item -LiteralPath $testsList -Destination "$dir/tests.txt"
        Copy-Item -LiteralPath $skipList -Destination "$dir/skip.txt"
        if ($case.Setup) { & $case.Setup $dir }
        $before = Invoke-Gate $case.Gate $dir
        & $case.Mutate $dir
        $after = Invoke-Gate $case.Gate $dir
        $red = @($after.Lines | Where-Object { $_.StartsWith('ЧЕРВОНЕ ') })

        if ($before.Code -eq 0 -and $after.Code -eq 1 -and $red.Count -eq 1 -and $red[0].Contains($case.Red)) {
            Write-Output "OK    $($case.Name): 0 → 1  $($red[0])"
        } else {
            $failed++
            Write-Output "FAIL  $($case.Name): коди $($before.Code) → $($after.Code), червоних $($red.Count), очікувано «$($case.Red)»"
            ($before.Lines + $after.Lines) | Select-Object -Last 15 | ForEach-Object { Write-Output "      $_" }
        }
    }
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
Write-Output "контролів: $($cases.Count), не пройшли: $failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
