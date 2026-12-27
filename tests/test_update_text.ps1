$ErrorActionPreference = 'Stop'
$path = if ($args.Count -gt 0) { [string]$args[0] } else { '/tmp/dt-repo/PCCare.ps1' }
$raw = Get-Content -LiteralPath $path -Raw
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)

$script:LogLines = New-Object System.Collections.ArrayList
$script:Warnings = New-Object System.Collections.ArrayList
$script:LogPath = ''
$script:LogRole = 'test'
$ScriptVersion = '1.21.24'
$StartedAt = Get-Date

$bad = 0
function Check($label, $got, $want) {
    $ok = ([string]$got -eq [string]$want)
    if (-not $ok) { $script:bad++ }
    Write-Host ("   {0,-58} {1,-22} {2}" -f $label, [string]$got, $(if ($ok) { 'OK' } else { 'WRONG (want ' + $want + ')' }))
}
function Say($t) { Write-Host $t }

# the string table only: the whole file brings UI types this host cannot load
$strStart = $raw.IndexOf('$script:Str = @{')
$strEnd = $raw.IndexOf("`n}", $strStart)
if ($strStart -lt 0 -or $strEnd -lt 0) { throw 'could not find the string table' }
Invoke-Expression "`$script:Lang = 'en'"
Invoke-Expression $raw.Substring($strStart, $strEnd - $strStart + 2)
# the table is only the first block: most strings are added later, one line
# each, and a check that loaded only the first block would miss them
$lateLines = 0
foreach ($ln in ($raw -split "`n")) {
    if ($ln.StartsWith('$script:Str[')) { Invoke-Expression $ln; $lateLines = $lateLines + 1 }
}
Check 'the later string lines were loaded' ([string]($lateLines -gt 500)) 'True'

$wanted = @('Get-TempFilePath','Get-UpdateStatePath','Test-UpdateBlocked','Save-UpdateAttempt','Clear-UpdateAttempt',
            'Log-Line','Ok-Line','Warn-Line','Write-LogFile','Initialize-Log','Get-LogPath','Invoke-LogRotation','T','T-Fmt','Get-OneLine','Fmt-Date')
$funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($f in $funcs) { if ($wanted -contains $f.Name) { . ([scriptblock]::Create($f.Extent.Text)) } }

Say ''
Say 'A. the version, in the script and in both readmes'
$m = [regex]::Match($raw, "ScriptVersion\s*=\s*'([0-9.]+)'")
$ver = [string]$m.Groups[1].Value
Check 'the script says which version it is' ([string]($ver -match '^[0-9]+\.[0-9]+\.[0-9]+$')) 'True'
Write-Host ('      version: ' + $ver)
Check 'the header comment says the same' ([string]($raw.Contains(' PC Care ' + $ver))) 'True'
$dir = Split-Path -Parent $path
foreach ($f in @('README.txt', 'README-arabic.txt')) {
    $p = Join-Path $dir $f
    $has = $false
    if (Test-Path -LiteralPath $p) { $has = [string]((Get-Content -LiteralPath $p -Raw).Contains($ver)) -eq 'True' }
    Check ('the readme carries this version: ' + $f) ([string]$has) 'True'
}

Say ''
Say 'B. no sentence promises something that does not happen'
# the program applies an update only when he presses the button and answers the
# install question. Nothing applies a download at start-up, so no sentence may
# say that it will.
$promises = @('next time the tool starts', 'next time the program starts', 'applied the next time',
              'applies it the next time', 'at the next start', 'on the next start')
$arabic = @('أول ما الأداة تفتح', 'أول ما البرنامج يفتح', 'هتتطبق', 'هيتطبق', 'هيشتغل أول ما')
$offenders = New-Object System.Collections.ArrayList
foreach ($k in @($script:Str.Keys)) {
    foreach ($lang in @('en', 'ar')) {
        $v = ''
        try { $v = [string]$script:Str[$k][$lang] } catch { $v = '' }
        if (-not $v) { continue }
        foreach ($pat in $promises) { if ($v.ToLowerInvariant().Contains($pat)) { $null = $offenders.Add($k + ' [' + $lang + '] ' + $pat) } }
        foreach ($pat in $arabic) { if ($v.Contains($pat)) { $null = $offenders.Add($k + ' [' + $lang + '] ' + $pat) } }
    }
}
if ($offenders.Count -gt 0) { foreach ($o in $offenders) { Write-Host ('      ' + $o) } }
Check 'sentences promising an apply at start-up' ([string]$offenders.Count) '0'
Check 'the staged line says when it was tried' ([string]([string]$script:Str['status.updateStaged']['en']).Contains('tried in the last six hours')) 'True'
Check 'and says the button retries it' ([string]([string]$script:Str['status.updateStaged']['en']).Contains('press Download update to retry')) 'True'
Check 'the arabic line says the same' ([string]([string]$script:Str['status.updateStaged']['ar']).Contains('اتجربت في آخر ست ساعات')) 'True'

Say ''
Say 'C. the old download path and its sentence are gone'
foreach ($gone in @('Start-UpdateDownload', 'dlg.update.body', 'dlg.update.title', 'status.updateVerified', 'status.updateDownloading')) {
    Check ('no mention of ' + $gone) ([string]$raw.Contains($gone)) 'False'
}
Check 'the install question is still there' ([string]$raw.Contains('dlg.update.apply.body')) 'True'
Check 'and still closes and opens the window' ([string]([string]$script:Str['dlg.update.apply.body']['en']).Contains('close and open again')) 'True'

Say ''
Say 'D. a press clears the six-hour guard, and the guard still stops a check'
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('pccare-text-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tempDir -Force
$wasTemp = [string]$env:TEMP
$env:TEMP = $tempDir
try {
    $statePath = Get-UpdateStatePath
    Check 'the state file lives in the temp folder' ([string]($statePath.StartsWith($tempDir))) 'True'
    Check 'nothing recorded means nothing blocked' ([string](Test-UpdateBlocked '9.9.9')) 'False'
    $null = Save-UpdateAttempt '9.9.9'
    Check 'a version just tried is blocked' ([string](Test-UpdateBlocked '9.9.9')) 'True'
    Check 'a different version is not blocked' ([string](Test-UpdateBlocked '9.9.8')) 'False'
    Clear-UpdateAttempt
    Check 'after a press nothing is blocked' ([string](Test-UpdateBlocked '9.9.9')) 'False'
    Check 'the state file is gone' ([string](Test-Path -LiteralPath $statePath)) 'False'
    Clear-UpdateAttempt
    Check 'clearing twice is quiet' ([string](Test-UpdateBlocked '9.9.9')) 'False'
} finally {
    $env:TEMP = $wasTemp
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
$click = [regex]::Match($raw, '\$btnDownload\.Add_Click\(\{[\s\S]{0,900}?\n\}\)')
Check 'the button handler was found' ([string]$click.Success) 'True'
$body = [string]$click.Value
$iClear = $body.IndexOf('Clear-UpdateAttempt')
$iCheck = $body.IndexOf('Start-UpdateCheck -Force')
Check 'the handler clears the guard' ([string]($iClear -gt 0)) 'True'
Check 'and clears it before the check starts' ([string]($iClear -lt $iCheck -and $iCheck -gt 0)) 'True'
$auto = [regex]::Match($raw, 'Start-UpdateCheck -CheckOnly')
Check 'the automatic check still only looks' ([string]$auto.Success) 'True'
$autoBody = [regex]::Match($raw, 'try \{ Start-UpdateCheck -CheckOnly \} catch')
Check 'the automatic check does not clear the guard' ([string]($raw -match 'Clear-UpdateAttempt[\s\S]{0,80}Start-UpdateCheck -CheckOnly')) 'False'

Say ''
Say 'E. the three render states are switches, and each one writes a real sentence'
$set = [regex]::Match($raw, "\[ValidateSet\('','ready','applying','failed'\)\]\s*\r?\n\s*\[string\]\`$RenderRollback")
Check 'the switch accepts exactly the three states' ([string]$set.Success) 'True'
Check 'the switch reaches the render code' ([string]$raw.Contains('if ($script:RenderRollback)')) 'True'
Check 'the render variable is assigned' ([string]$raw.Contains('$script:RenderRollback = [string]$RenderRollback')) 'True'
$block = [regex]::Match($raw, 'if \(\$script:RenderRollback\) \{[\s\S]{0,2600}?\n    \}')
Check 'the render block was found' ([string]$block.Success) 'True'
foreach ($k in @('status.updateReady', 'status.updateApplying', 'status.updateFailed')) {
    Check ('the render state writes ' + $k) ([string]([string]$block.Value).Contains("'" + $k + "'")) 'True'
}
Check 'each state is recorded for the summary' ([string]([string]$block.Value).Contains("`$facts['renderRollback']")) 'True'
Check 'the state is logged' ([string]([string]$block.Value).Contains('Log-Line')) 'True'
Check 'nothing is downloaded by the render state' ([string]([string]$block.Value).Contains('Invoke-WebRequest')) 'False'
Check 'nothing is applied by the render state' ([string]([string]$block.Value).Contains('Start-SelfUpdate')) 'False'

Say ''
Say 'F. the update sentences fit the line at the bottom of the window'
# The status line is 560 px wide at Segoe UI 9pt, which holds about 88
# characters. A version such as 1.21.25 is seven characters where {0} is four,
# so a template of 84 characters is 88 on the screen. Anything longer used to
# lose its end without a mark, which is how this was found.
foreach ($k in @('status.updateReady', 'status.updateApplying', 'status.updateStaged', 'status.updateFailed')) {
    foreach ($lang in @('en', 'ar')) {
        $v = ''
        try { $v = [string]$script:Str[$k][$lang] } catch { $v = '' }
        $shown = $v.Length + 3
        Check ('fits one line: ' + $k + ' [' + $lang + '] ' + [string]$shown + ' chars') ([string]($shown -le 88)) 'True'
    }
}
Check 'the line ends in three dots as a net' ([string]$raw.Contains('$lblStatus.AutoEllipsis = $true')) 'True'

Say ''
Say 'G. every string still has both languages'
$missing = New-Object System.Collections.ArrayList
foreach ($k in @($script:Str.Keys)) {
    # app.machine is empty on purpose: it is filled with the name of the machine
    # when the window opens, so an empty value there is not a missing language
    if ($k -eq 'app.machine') { continue }
    foreach ($lang in @('en', 'ar')) {
        $v = ''
        try { $v = [string]$script:Str[$k][$lang] } catch { $v = '' }
        if (-not $v.Trim()) { $null = $missing.Add($k + ' [' + $lang + ']') }
    }
}
if ($missing.Count -gt 0) { foreach ($x in $missing) { Write-Host ('      ' + $x) } }
Check 'strings with a language missing' ([string]$missing.Count) '0'

Say ''
if ($bad -gt 0) {
    Say ('FAILED: ' + [string]$bad + ' checks')
    exit 1
}
Say 'ALL GOOD'
exit 0
