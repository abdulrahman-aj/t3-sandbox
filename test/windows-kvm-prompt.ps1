# Tests install.ps1's Confirm-Kvm, which asks to run `wsl --shutdown` when the
# distro has no /dev/kvm, and says whether `t3-sandbox up` may run. WSL, the
# prompt and Task Scheduler are replaced by stand-ins; the boot task's
# restart throws Access is denied unelevated, as an admin's task does for the
# tray's -Update. Runs anywhere PowerShell does.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
function Assert($ok, [string]$what) { if (-not $ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'windows/install.ps1'), [ref]$null, [ref]$null)
$f = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Confirm-Kvm' }, $true)
. ([scriptblock]::Create($f.Extent.Text))

# Assigned, not declared, so they don't look like state-changing functions
# of this script.
${function:Test-DistroKvm} = { $script:kvm }
${function:Get-RunningDistro} = { @('Ubuntu') }
${function:Read-Answer} = { $script:answer }
${function:Invoke-Native} = { if ($args -contains '--shutdown') { $script:shutdowns++; $script:kvm = $script:kvmAfter } }
${function:Test-Admin} = { $script:admin }
${function:Get-ScheduledTask} = { [pscustomobject]@{ State = 'Running' } }
${function:Invoke-BootTask} = { if (-not $script:admin) { throw 'Access is denied.' }; $script:restarts++; $true }

function Use-Case($kvm, $answer, $admin, $kvmAfter = $true) {
  $script:kvm = $kvm; $script:answer = $answer; $script:admin = $admin; $script:kvmAfter = $kvmAfter
  $script:shutdowns = 0; $script:restarts = 0
}

Use-Case $true 'n' $false
Assert ((Confirm-Kvm) -and $script:shutdowns -eq 0) 'with KVM, up runs without a shutdown'

Use-Case $false 'n' $false
Assert (-not (Confirm-Kvm) -and $script:shutdowns -eq 0) 'declined, up doesn''t run and nothing shuts down'

Use-Case $false 'y' $false
Assert ((Confirm-Kvm) -and $script:shutdowns -eq 1 -and $script:restarts -eq 0) 'accepted unelevated, up runs without restarting the boot task'

Use-Case $false 'y' $true
Assert ((Confirm-Kvm) -and $script:restarts -eq 1) 'accepted elevated, up runs after the boot task restarts'

Use-Case $false 'y' $false $false
$threw = $false
try { Confirm-Kvm | Out-Null } catch { $threw = $true }
Assert $threw 'still no KVM after the shutdown ends setup'
