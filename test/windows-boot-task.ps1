# Tests install.ps1's Invoke-BootTask, which decides whether a start of the
# boot task worked, against a stand-in Task Scheduler: real starts can't be
# timed to hit the cases that matter. Runs anywhere PowerShell does.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
function Assert($ok, [string]$what) { if (-not $ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'windows/install.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Test-TaskStarted', 'Invoke-BootTask' }, $true)) {
  . ([scriptblock]::Create($f.Extent.Text))
}
$dir = Join-Path ([IO.Path]::GetTempPath()) "t3-boot-task-test-$PID"
New-Item -ItemType Directory -Force $dir | Out-Null
$log = Join-Path $dir 'keep-running.log'

# The stand-in: the task's state, its last run's start time, and a hook for
# each state query. Assigned, not declared, so they replace the cmdlets
# without looking like state-changing functions of this script.
${function:Stop-ScheduledTask} = { }
${function:Start-ScheduledTask} = { & $script:onStart }
${function:Get-ScheduledTaskInfo} = { [pscustomobject]@{ LastRunTime = $script:lastRun } }
${function:Get-ScheduledTask} = { $script:polls++; & $script:onPoll; [pscustomobject]@{ State = $script:state } }

try {
  # An earlier run ended just under a second before this start, and the new
  # instance takes a few seconds to leave Ready, then starts the distro.
  Remove-Item $log -ErrorAction SilentlyContinue
  $script:state = 'Ready'; $script:polls = 0; $script:lastRun = (Get-Date).AddMilliseconds(-500)
  $script:onStart = { }
  $script:onPoll = {
    if ($script:polls -eq 3) {
      $script:state = 'Running'; $script:lastRun = Get-Date
      Add-Content $log "$(Get-Date -Format s) started t3-sandbox"
    }
  }
  Assert (Invoke-BootTask) 'an earlier run that just ended doesn''t count as this start failing'

  # This start's run ends at once without starting the distro.
  Remove-Item $log -ErrorAction SilentlyContinue
  $script:state = 'Ready'; $script:polls = 0; $script:lastRun = (Get-Date).AddMinutes(-1)
  $script:onStart = { $script:lastRun = Get-Date }
  $script:onPoll = { }
  $start = Get-Date
  $ok = Invoke-BootTask
  Assert (-not $ok -and ((Get-Date) - $start).TotalSeconds -lt 10) 'a run of this start that ended fails early'
} finally {
  Remove-Item -Recurse -Force $dir
}
