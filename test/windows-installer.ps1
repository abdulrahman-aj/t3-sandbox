# Tests windows/install.ps1 on a Windows machine where it may change things,
# such as a CI runner: checks that setup and update leave the distro running
# and usable, checks that the boot task keeps the PC awake, then uninstalls.
# Run elevated. A GitHub runner has no nested KVM and
# no Tailscale login, so `t3-sandbox up` isn't run.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$dir = Join-Path $env:LOCALAPPDATA 't3-sandbox'
$distro = 't3-sandbox'
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
$env:WSL_UTF8 = '1'

function Invoke-Checked {
  $exe = $args[0]; $rest = @($args | Select-Object -Skip 1)
  $ErrorActionPreference = 'Continue'
  & $exe @rest
  if ($LASTEXITCODE -ne 0) { throw "$exe $($rest -join ' ') failed with exit code $LASTEXITCODE" }
}
function Invoke-Install { Invoke-Checked powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\windows\install.ps1" -SetupOnly @args }
function Invoke-InDistro { Invoke-Checked $wsl -d $distro -u root --exec @args }
function Assert($ok, [string]$what) { if (-not $ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

function Get-InitStart { Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat }

function Assert-Setup([string]$agents) {
  Assert ((Invoke-InDistro cat /proc/1/comm) -eq 'systemd') 'systemd runs the distro'
  Assert ((Invoke-Checked $wsl -d $distro --exec id -un) -eq 'agent') 'agent is the default user'
  Assert ((Invoke-InDistro cat /sys/class/net/eth0/mtu) -eq '1340') 'eth0 MTU is 1340'
  # This shell predates setup, so use the PATH a new terminal would inherit.
  $path = $env:Path
  try {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    Assert (@(($userPath -split ';') -eq "$dir\bin").Count -eq 1) 'the command has one entry on the user PATH'
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + $userPath
    $help = Invoke-Checked t3-sandbox help
  } finally { $env:Path = $path }
  $name = [regex]::Escape("$($env:COMPUTERNAME.ToLower())-win-sandbox")
  Assert ($help -match "^T3_SANDBOX_NAME\b.*\b$name\b") 'the Windows command uses the WSL sandbox name'
  if ($agents) {
    Assert ($help -match "^T3_SANDBOX_AGENTS\b[^):]*:\s*$agents\)") 'setup preserves the configured agent list'
  }
}

# The runner has no distro yet, so the .wslconfig change mustn't come with a
# warning that WSL is running.
Invoke-Install | Tee-Object -Variable first
Assert (-not ($first -match 'WSL is running')) 'with no distro running, setup doesn''t say WSL is running'
Assert-Setup

# Bash can survive a BOM before the setup script's opening comment, but gh
# rejects a token with that prefix. Exercise the same pipe without a login.
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'windows/install.ps1'), [ref]$null, [ref]$null)
$send = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Send-Distro' }, $true)
. ([scriptblock]::Create($send.Extent.Text))
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
Assert ($null -eq (Send-Distro 'exit 0' agent 'sh -e')) 'a command sent through WSL stdin runs quietly'

# A setting without a final newline must survive setup adding the name.
Invoke-InDistro sh -c "printf 'T3_SANDBOX_AGENTS=codex' > /home/agent/.config/t3-sandbox/config"

# A needless restart interrupts work in the running distro.
$init = Get-InitStart
foreach ($mode in 'setup', 'update') {
  & {
    if ($mode -eq 'update') { Invoke-Install -Update } else { Invoke-Install }
  } | Tee-Object -Variable rerun
  # Changing .wslconfig while WSL runs asks the user to restart it.
  Assert (-not ($rerun -match 'WSL is running')) "another $mode leaves .wslconfig alone"
  Assert ((Get-InitStart) -eq $init) "another $mode leaves the distro running"
  Assert-Setup codex
}

# Task Scheduler's default skips a task on battery; both tasks share settings.
$settings = (Get-ScheduledTask -TaskName 't3-sandbox').Settings
Assert ($settings.DisallowStartIfOnBatteries -eq $false -and $settings.StopIfGoingOnBatteries -eq $false) 'the tasks run on battery'

# A run interrupted while it changes wsl.conf must still restart the distro
# when retried. Here the run fails at the restart marker, made unwritable,
# which must succeed before setup writes wsl.conf.
$init = Get-InitStart
Invoke-InDistro sh -c "sed -i '/^default=/d' /etc/wsl.conf && rm -f /var/lib/t3-sandbox/wsl-conf-pending && chattr +i /var/lib/t3-sandbox"
$failed = $false
try { Invoke-Install } catch { $failed = $true }
Assert $failed 'the interrupted run fails'
Invoke-InDistro chattr -i /var/lib/t3-sandbox
Invoke-Install
$restarted = Get-InitStart
Assert ($restarted -ne $init) 'a retry restarts the distro for the wsl.conf change'
Invoke-Install
Assert ((Get-InitStart) -eq $restarted) 'the run after that restart leaves the distro running'
Assert-Setup codex

# Setup stops the task before each start and stops on an error, so stopping
# a task that isn't running must succeed.
Stop-ScheduledTask -TaskName 't3-sandbox'
Start-ScheduledTask -TaskName 't3-sandbox'
# The task polls every minute, so stay-awake turns on within about one. The
# distro already runs, as when setup restarts the task, so the first check
# also restarts tailscaled, in case a sleep went unnoticed. The runner has no
# sandbox, so only the attempt shows.
$deadline = (Get-Date).AddMinutes(3)
do {
  Start-Sleep -Seconds 10
  $requests = Invoke-Checked powercfg.exe /requests
  $system = ($requests -join "`n") -replace '(?s).*SYSTEM:\s*(.*?)\s*AWAYMODE:.*', '$1'
  $taskLog = Get-Content "$dir\keep-running.log" -ErrorAction SilentlyContinue
} until (($system -match 'powershell' -and $taskLog -match 'restarted tailscaled') -or (Get-Date) -gt $deadline)
$taskLog
Assert ((Get-ScheduledTask -TaskName 't3-sandbox').State -eq 'Running') 'the boot task keeps running'
Assert ($system -match 'powershell') 'the boot task keeps the PC awake'
Assert ($taskLog -match 'restarted tailscaled') 'a boot task started while the distro runs tries to restart tailscaled (the runner has no sandbox, so only the attempt shows)'

# The tray icon starts at logon from the Run key. Started the same way, it
# keeps running and polling the distro without logging an error.
function Get-Tray { Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.CommandLine -like '*tray.ps1*' } }
$run = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').'t3-sandbox-tray'
Assert ($run -like "conhost.exe *$dir\tray.ps1*") 'setup starts the tray icon at logon'
Start-Process conhost.exe -ArgumentList ($run -replace '^conhost\.exe ', '')
Start-Sleep -Seconds 30
Get-Content "$dir\tray.log" -ErrorAction SilentlyContinue
Assert (Get-Tray) 'the tray icon keeps running'
Assert (-not (Test-Path "$dir\tray.log")) 'the tray icon logs no errors'

Invoke-Checked powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\uninstall.ps1" -Yes
Assert (-not (Get-Tray)) 'uninstall stops the tray icon'
Assert ($null -eq (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').'t3-sandbox-tray') 'uninstall removes the tray icon from logon'
Assert (-not (Get-ScheduledTask -TaskName 't3-sandbox' -ErrorAction SilentlyContinue)) 'uninstall removes the task'
Assert (-not ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' -contains "$dir\bin")) 'uninstall removes the command from PATH'
Assert (-not (Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
      Where-Object { $_.GetValue('DistributionName') -eq 't3-sandbox' })) 'uninstall removes the distro'
