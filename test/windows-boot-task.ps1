# Tests install.ps1's Invoke-BootTask, which decides whether a start of the
# boot task worked from the log keep-running.ps1 writes. Task Scheduler is
# replaced by a stand-in whose start writes to the log, or doesn't. Runs
# anywhere PowerShell does.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
function Assert($ok, [string]$what) { if (-not $ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'windows/install.ps1'), [ref]$null, [ref]$null)
$f = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-BootTask' }, $true)
. ([scriptblock]::Create($f.Extent.Text))
$dir = Join-Path ([IO.Path]::GetTempPath()) "t3-boot-task-test-$PID"
New-Item -ItemType Directory -Force $dir | Out-Null
$log = Join-Path $dir 'keep-running.log'

# Assigned, not declared, so they replace the cmdlets without looking like
# state-changing functions of this script.
${function:Stop-ScheduledTask} = { & $script:onStop }
${function:Start-ScheduledTask} = { & $script:onStart }
${function:Get-ScheduledTask} = { [pscustomobject]@{ State = $script:state } }
$script:onStop = { $script:state = 'Ready' }
function Add-Started { Add-Content $log "$(Get-Date -Format s) started t3-sandbox" }

try {
  # A line from a run just before this start, and no new run.
  Remove-Item $log -ErrorAction SilentlyContinue
  Add-Content $log "$((Get-Date).AddMilliseconds(-500).ToString('s')) started t3-sandbox"
  $script:onStart = { }
  Assert (-not (Invoke-BootTask 3)) 'a start line from before this start doesn''t count'

  $script:onStart = { Add-Started }
  Assert (Invoke-BootTask 3) 'a start line after this start counts'

  Remove-Item $log
  Assert (Invoke-BootTask 3) 'a start line counts when the log didn''t exist before'

  # A run that never gets to write its log: polling a missing file mustn't throw.
  Remove-Item $log
  $script:onStart = { }
  Assert (-not (Invoke-BootTask 3)) 'a run that writes no log fails'
  $script:onStart = { Add-Started }

  # keep-running.ps1 deletes a log over 1 MB when it starts.
  Add-Content $log (('x' * 100) + "`n" + ('x' * 100))
  $script:onStart = { Remove-Item $log; Add-Started }
  Assert (Invoke-BootTask 3) 'a start line counts when the run started a new log'

  # A run that doesn't stop could log the start line itself, so setup ends.
  $script:state = 'Running'
  $stops = [ordered]@{ 'whose stop fails' = { throw 'Access is denied.' }; 'that keeps running' = { } }
  foreach ($case in $stops.Keys) {
    $script:onStop = $stops[$case]
    $threw = $false
    try { Invoke-BootTask 3 | Out-Null } catch { $threw = $true }
    Assert $threw "a task $case ends setup"
  }
} finally {
  Remove-Item -Recurse -Force $dir
}
