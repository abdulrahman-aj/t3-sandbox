# Run by the t3-sandbox scheduled task, which install.ps1 registers to start at
# boot, before anyone logs in. Starts the distro, then stays running to:
# - keep the PC from sleeping when idle while the distro runs, unless the
#   distro's config sets T3_SANDBOX_STAY_AWAKE=0;
# - restart tailscaled in the sandbox after Windows wakes from sleep, since
#   it can't reach Tailscale's control plane until then (docs/windows.md).
# Logs what it does to keep-running.log beside it.

# Not 'Stop': a native command's stderr would then end the loop.
$ErrorActionPreference = 'Continue'
# This path, not System32's wsl.exe stub, works from session 0 (WSL #9231).
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
$env:WSL_UTF8 = '1'
$log = Join-Path $PSScriptRoot 'keep-running.log'
$every = 60

function Add-LogLine([string]$message) {
  Add-Content -Path $log -Value "$(Get-Date -Format s) $message"
}

# The first NAME=value line wins, with one pair of quotes dropped, as
# bin/t3-sandbox reads the file.
function Get-Setting([string[]]$config, [string]$name) {
  foreach ($line in $config) {
    if ($line -match "^\s*$name=(.*)$") {
      $value = $Matches[1].TrimEnd("`r")
      if ($value -match '^"(.*)"$' -or $value -match "^'(.*)'$") { $value = $Matches[1] }
      return $value
    }
  }
  return ''
}

# ES_SYSTEM_REQUIRED blocks idle sleep only: the display still turns off, and
# sleep from the Start menu, lid or power button still works. ES_CONTINUOUS
# keeps it set until this thread clears it or exits.
Add-Type -Namespace T3Sandbox -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
'@
$continuous = [uint32]'0x80000000'
$systemRequired = [uint32]'0x00000001'

if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Remove-Item $log }

# Setup restarts this task, maybe after a sleep the old run hadn't noticed
# yet. A run that finds the distro running treats its first check as a wake.
$wasRunning = @(& $wsl --list --running --quiet | ForEach-Object { $_.Trim() }) -contains 't3-sandbox'

# At boot the WSL service may not take requests yet, so retry for a while.
for ($try = 1; ; $try++) {
  & $wsl -d t3-sandbox -u root --exec true
  if ($LASTEXITCODE -eq 0) { break }
  if ($try -ge 20) { Add-LogLine "couldn't start t3-sandbox (wsl.exe exit $LASTEXITCODE); giving up"; exit 1 }
  Start-Sleep -Seconds 30
}
Add-LogLine 'started t3-sandbox'

$awake = $false
$last = if ($wasRunning) { [DateTime]::MinValue } else { [DateTime]::UtcNow }
while ($true) {
  Start-Sleep -Seconds $every
  # Nothing in this loop runs while Windows sleeps, so a gap far past the
  # interval means it slept. A clock correction can look the same; the cost
  # is one needless tailscaled restart.
  $now = [DateTime]::UtcNow
  $woke = ($now - $last).TotalSeconds -gt 3 * $every
  $last = $now

  # Checked, not started: after a `wsl --shutdown` the sandbox stays down
  # until the next boot or a manual `t3-sandbox up`, and the PC may sleep.
  $running = @(& $wsl --list --running --quiet | ForEach-Object { $_.Trim() }) -contains 't3-sandbox'
  $config = @()
  if ($running) { $config = & $wsl -d t3-sandbox -u root --exec cat /home/agent/.config/t3-sandbox/config }

  $want = $running -and (Get-Setting $config 'T3_SANDBOX_STAY_AWAKE') -ne '0'
  if ($want -ne $awake) {
    if ($want) {
      [void][T3Sandbox.Power]::SetThreadExecutionState($continuous -bor $systemRequired)
      Add-LogLine 'keeping the PC awake'
    } else {
      [void][T3Sandbox.Power]::SetThreadExecutionState($continuous)
      Add-LogLine 'letting the PC sleep when idle'
    }
    $awake = $want
  }

  if ($woke -and $running) {
    $name = Get-Setting $config 'T3_SANDBOX_NAME'
    if (-not $name) { $name = "$($env:COMPUTERNAME.ToLower())-win-sandbox" }
    & $wsl -d t3-sandbox -u root --exec incus exec $name '--' systemctl restart tailscaled
    Add-LogLine "woke from sleep; restarted tailscaled in $name (exit $LASTEXITCODE)"
  }
}
