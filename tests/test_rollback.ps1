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

$bad = 0
function Check($label, $got, $want) {
    $ok = ([string]$got -eq [string]$want)
    if (-not $ok) { $script:bad++ }
    Write-Host ("   {0,-56} {1,-24} {2}" -f $label, [string]$got, $(if ($ok) { 'OK' } else { 'WRONG (want ' + $want + ')' }))
}
function Say($t) { Write-Host $t }

# the string table only: the whole file brings UI types this host cannot load,
# so the table and the individual functions are lifted out by name instead
$strStart = $raw.IndexOf('$script:Str = @{')
$strEnd = $raw.IndexOf("`n}", $strStart)
if ($strStart -lt 0 -or $strEnd -lt 0) { throw 'could not find the string table' }
Invoke-Expression "`$script:Lang = 'en'"
Invoke-Expression $raw.Substring($strStart, $strEnd - $strStart + 2)

$wanted = @('Get-RollbackPath','Get-RollbackRecord','Save-RollbackRecord','Clear-RollbackRecord','Test-RollbackAvailable',
            'New-RollbackScript','Start-SelfRollback','Update-RollbackButton','Remove-StaleUpdateFiles','Start-SelfUpdate',
            'Log-Line','Ok-Line','Warn-Line','Write-LogFile','Initialize-Log','Get-LogPath','Invoke-LogRotation','Fmt-Date','Get-OneLine','Get-SizeText','T','T-Fmt','Test-ArabicMode','Format-BidiText','Format-BidiRun','Format-BidiWhole')
$funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($f in $funcs) { if ($wanted -contains $f.Name) { . ([scriptblock]::Create($f.Extent.Text)) } }

$root = '/tmp/rolltest'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
$null = New-Item -ItemType Directory -Path $root -Force
function Get-InstallDir { return $root }
function Test-FolderWritable { param($d) return $true }
function Set-Status { param($t) $script:lastStatus = $t }
function Get-SelfPath { return (Join-Path $root 'PCCare.exe') }
$script:lastStatus = ''
Set-Content -LiteralPath (Join-Path $root 'PCCare.exe') -Value 'new' -NoNewline
Set-Content -LiteralPath (Join-Path $root 'PCCare.previous.exe') -Value 'old' -NoNewline

Say ''
Say 'A. the record: nothing saved means no rollback'
Check 'no record yet' ([string](Test-RollbackAvailable)) 'False'
Check 'no record reads as null' ([string]($null -eq (Get-RollbackRecord))) 'True'

Say ''
Say 'B. a record that describes the file that is really there'
Check 'save' ([string](Save-RollbackRecord -Version '1.21.22' -File 'PCCare.previous.exe')) 'True'
$rec = Get-RollbackRecord
Check 'version read back' $rec.version '1.21.22'
Check 'file read back' $rec.file 'PCCare.previous.exe'
Check 'rollback is offered' ([string](Test-RollbackAvailable)) 'True'

Say ''
Say 'C. a record whose file has gone is not a rollback'
Move-Item -LiteralPath (Join-Path $root 'PCCare.previous.exe') -Destination (Join-Path $root 'x.bin')
Check 'missing file is not offered' ([string](Test-RollbackAvailable)) 'False'
Move-Item -LiteralPath (Join-Path $root 'x.bin') -Destination (Join-Path $root 'PCCare.previous.exe')
Check 'and comes back when the file does' ([string](Test-RollbackAvailable)) 'True'

Say ''
Say 'D. the same version is not a rollback'
$null = Save-RollbackRecord -Version '1.21.23' -File 'PCCare.previous.exe'
Check 'same version is not offered' ([string](Test-RollbackAvailable)) 'False'
$null = Save-RollbackRecord -Version '1.21.22' -File 'PCCare.previous.exe'

Say ''
Say 'E. the rollback program itself'
$rp = New-RollbackScript -InstallDir $root -PrevFile 'PCCare.previous.exe' -WaitPid 4242 -Target (Join-Path $root 'PCCare.exe') -NewerKeep 'PCCare.newer.exe'
Check 'a rollback program was written' ([string](Test-Path -LiteralPath $rp)) 'True'
$body = ''
if ($rp) { $body = [System.IO.File]::ReadAllText($rp) }
Check 'it waits for this process' ([string]($body -like '*$wait = 4242*')) 'True'
Check 'it puts the earlier file back' ([string]($body -like '*Copy-Item -LiteralPath $old -Destination $exe*')) 'True'
Check 'it keeps the newer file aside first' ([string]($body -like '*Move-Item -LiteralPath $exe -Destination $keepPath*')) 'True'
Check 'it removes the record' ([string]($body -like '*PCCare.rollback.json*')) 'True'
Check 'it starts the program again' ([string]($body -like '*Start-Process -FilePath $target*')) 'True'
Check 'it never deletes the folder' ([string]($body -notlike '*Remove-Item -LiteralPath $dir*')) 'True'

Say ''
Say 'F. the start-up clean-up keeps what the button needs'
$null = Remove-StaleUpdateFiles
Check 'the earlier copy survives with a record' ([string](Test-Path -LiteralPath (Join-Path $root 'PCCare.previous.exe'))) 'True'
$null = Clear-RollbackRecord
$null = Remove-StaleUpdateFiles
Check 'and goes when no record describes it' ([string](Test-Path -LiteralPath (Join-Path $root 'PCCare.previous.exe'))) 'False'

Say ''
Say 'G. the words exist in both languages'
$script:Lang = 'en'
$en = T-Fmt 'btn.rollback' @('1.21.22')
$script:Lang = 'ar'
$arTxt = T-Fmt 'btn.rollback' @('1.21.22')
$script:Lang = 'en'
Check 'english label' $en 'Go back to 1.21.22'
$arabic = [regex]'[\u0600-\u06FF]'
Check 'arabic label is arabic' ([string]$arabic.IsMatch($arTxt)) 'True'
Check 'arabic label keeps the number' ([string]($arTxt -like '*1.21.22*')) 'True'
foreach ($k in @('dlg.rollback.title', 'dlg.rollback.body', 'status.rollbackApplying', 'status.rollbackFailed', 'status.rollbackNone')) {
    $has = $false
    try { $has = ($script:Str.ContainsKey($k) -and [string]$script:Str[$k].en -and [string]$script:Str[$k].ar) } catch { $has = $false }
    Check ('both languages for ' + $k) ([string]$has) 'True'
}

Say ''
Say 'H. the update keeps the file it replaces, and records it'
$upd = ''
try { $upd = ($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | Where-Object { $_.Name -eq 'Start-SelfUpdate' })[0].Extent.Text } catch { $upd = '' }
Check 'the earlier file is named for rollback' ([string]($upd -like '*PCCare.previous.exe*')) 'True'
Check 'the record is saved after the swap' ([string]($upd -like '*Save-RollbackRecord*')) 'True'

Say ''
if ($script:bad -eq 0) { Write-Host 'ALL GOOD'; exit 0 }
Write-Host ("FAILURES: " + $script:bad)
exit 1
