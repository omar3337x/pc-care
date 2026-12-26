$ErrorActionPreference = 'Stop'
$path = if ($args.Count -gt 0) { [string]$args[0] } else { '/tmp/dt-repo/PCCare.ps1' }
$raw = Get-Content -LiteralPath $path -Raw
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)

$script:LogLines = New-Object System.Collections.ArrayList
$script:Warnings = New-Object System.Collections.ArrayList
$script:LogPath = ''
$script:LogRole = 'test'
$ScriptVersion = '1.21.23'
$StartedAt = Get-Date

$pwshBin = (Get-Process -Id $PID).Path
if (-not $pwshBin) { $pwshBin = 'pwsh' }
$bad = 0
function Check($label, $got, $want) {
    $ok = ([string]$got -eq [string]$want)
    if (-not $ok) { $script:bad++ }
    Write-Host ("   {0,-54} {1,-20} {2}" -f $label, [string]$got, $(if ($ok) { 'OK' } else { 'WRONG (want ' + $want + ')' }))
}
function Say($t) { Write-Host $t }

$strStart = $raw.IndexOf('$script:Str = @{')
$strEnd = $raw.IndexOf("`n}", $strStart)
Invoke-Expression "`$script:Lang = 'en'"
Invoke-Expression $raw.Substring($strStart, $strEnd - $strStart + 2)

$wanted = @('Restore-PreviousProgram','New-RollbackScript','Get-RollbackRecord','Save-RollbackRecord','Clear-RollbackRecord','Get-RollbackPath',
            'Log-Line','Ok-Line','Warn-Line','Write-LogFile','Initialize-Log','Get-LogPath','Invoke-LogRotation','Fmt-Date','Get-OneLine','T','T-Fmt')
$funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($f in $funcs) { if ($wanted -contains $f.Name) { . ([scriptblock]::Create($f.Extent.Text)) } }

# ---------------------------------------------------------------- a real swap
$root = '/tmp/rollrun'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
$null = New-Item -ItemType Directory -Path $root -Force
function Get-InstallDir { return $root }

[System.IO.File]::WriteAllText((Join-Path $root 'PCCare.exe'), 'NEW-VERSION')
[System.IO.File]::WriteAllText((Join-Path $root 'PCCare.previous.exe'), 'OLD-VERSION')
$null = Save-RollbackRecord -Version '1.21.22' -File 'PCCare.previous.exe'
$null = Set-Content -LiteralPath (Join-Path $root 'PCCare.log') -Value 'start'

Say ''
Say 'A. before the rollback the newer version is the one in place'
Check 'exe is the newer one' ([System.IO.File]::ReadAllText((Join-Path $root 'PCCare.exe'))) 'NEW-VERSION'
Check 'a record exists' ([string]($null -ne (Get-RollbackRecord))) 'True'

# the generated program, run the way the tool runs it (a separate PowerShell
# process that outlives the window). The wait pid does not exist, so it goes
# straight on to the swap.
$rp = New-RollbackScript -InstallDir $root -PrevFile 'PCCare.previous.exe' -WaitPid 999999 -Target (Join-Path $root 'PCCare.exe') -NewerKeep 'PCCare.newer.exe'
Check 'the rollback program exists' ([string](Test-Path -LiteralPath $rp)) 'True'
$out = & $pwshBin -NoProfile -File $rp 2>&1
$code = $LASTEXITCODE
Check 'it ran without an error exit' ([string]($code -eq 0 -or $code -eq 1)) 'True'

Say ''
Say 'B. after it ran, the earlier version is in place and the newer one is kept'
Check 'exe is the earlier version again' ([System.IO.File]::ReadAllText((Join-Path $root 'PCCare.exe'))) 'OLD-VERSION'
Check 'the newer file was kept aside' ([System.IO.File]::ReadAllText((Join-Path $root 'PCCare.newer.exe'))) 'NEW-VERSION'
Check 'the earlier file is not left behind' ([string](Test-Path -LiteralPath (Join-Path $root 'PCCare.previous.exe'))) 'False'
Check 'the record is gone, so it cannot loop' ([string](Test-Path -LiteralPath (Join-Path $root 'PCCare.rollback.json'))) 'False'
Check 'the rollback program removed itself' ([string](Test-Path -LiteralPath $rp)) 'False'

Say ''
Say 'C. the log says what happened, in English'
$log = ''
try { $log = [System.IO.File]::ReadAllText((Join-Path $root 'PCCare.log')) } catch { $log = '' }
Check 'the log has the rollback lines' ([string]($log -like '*[rollback]*')) 'True'
Check 'it says the earlier file is back' ([string]($log -like '*earlier program file is back in place*')) 'True'

Say ''
Say 'C2. putting the program back when the update cannot go on'
$root3 = '/tmp/rollrun3'
if (Test-Path -LiteralPath $root3) { Remove-Item -LiteralPath $root3 -Recurse -Force }
$null = New-Item -ItemType Directory -Path $root3 -Force
[System.IO.File]::WriteAllText((Join-Path $root3 'PCCare.exe'), 'NEW-VERSION')
[System.IO.File]::WriteAllText((Join-Path $root3 'PCCare.previous.exe'), 'OLD-VERSION')
$null = Save-RollbackRecord -Version '1.21.22' -File 'PCCare.previous.exe'
$restored = Restore-PreviousProgram -Dir $root3 -Self (Join-Path $root3 'PCCare.exe')
Check 'it says it put the program back' ([string]$restored) 'True'
Check 'the earlier version is in place again' ([System.IO.File]::ReadAllText((Join-Path $root3 'PCCare.exe'))) 'OLD-VERSION'
Check 'the kept copy is gone' ([string](Test-Path -LiteralPath (Join-Path $root3 'PCCare.previous.exe'))) 'False'
Check 'the record is dropped with it' ([string](Test-Path -LiteralPath (Join-Path $root3 'PCCare.rollback.json'))) 'False'

Say ''
Say 'D. when the earlier file is gone, nothing moves and the log says so'
$root2 = '/tmp/rollrun2'
if (Test-Path -LiteralPath $root2) { Remove-Item -LiteralPath $root2 -Recurse -Force }
$null = New-Item -ItemType Directory -Path $root2 -Force
[System.IO.File]::WriteAllText((Join-Path $root2 'PCCare.exe'), 'NEW-VERSION')
[System.IO.File]::WriteAllText((Join-Path $root2 'PCCare.log'), 'start')
function Get-InstallDir { return $root2 }
$rp2 = New-RollbackScript -InstallDir $root2 -PrevFile 'PCCare.previous.exe' -WaitPid 999999 -Target (Join-Path $root2 'PCCare.exe') -NewerKeep 'PCCare.newer.exe'
$null = & $pwshBin -NoProfile -File $rp2 2>&1
Check 'the program file was not touched' ([System.IO.File]::ReadAllText((Join-Path $root2 'PCCare.exe'))) 'NEW-VERSION'
Check 'nothing was moved aside' ([string](Test-Path -LiteralPath (Join-Path $root2 'PCCare.newer.exe'))) 'False'
$log2 = ''
try { $log2 = [System.IO.File]::ReadAllText((Join-Path $root2 'PCCare.log')) } catch { $log2 = '' }
Check 'the log says it could not put it back' ([string]($log2 -like '*could not be put back*')) 'True'

Say ''
if ($script:bad -eq 0) { Write-Host 'ALL GOOD'; exit 0 }
Write-Host ("FAILURES: " + $script:bad)
exit 1
