# Tests windows/install.ps1 on a Windows machine where it may change things,
# such as a CI runner: runs it twice with -SetupOnly and checks that the
# second run changes nothing, starts the boot task and checks it keeps the PC
# awake, then uninstalls. Run elevated. A GitHub runner has no nested KVM and
# no Tailscale login, so `t3-sandbox up` isn't run.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$dir = Join-Path $env:LOCALAPPDATA 't3-sandbox'
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
$env:WSL_UTF8 = '1'

function Invoke-Checked {
  $exe = $args[0]; $rest = @($args | Select-Object -Skip 1)
  $ErrorActionPreference = 'Continue'
  & $exe @rest
  if ($LASTEXITCODE -ne 0) { throw "$exe $($rest -join ' ') failed with exit code $LASTEXITCODE" }
}
function Invoke-Install { Invoke-Checked powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\windows\install.ps1" -SetupOnly }
function Invoke-InDistro { Invoke-Checked $wsl -d t3-sandbox -u root --exec @args }
function Assert($ok, [string]$what) { if (-not $ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

# Everything a re-run could change, including when the distro's systemd
# started, which a needless restart of the distro would move.
function Get-State {
  [ordered]@{
    distro    = (Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' |
        Where-Object { $_.GetValue('DistributionName') -eq 't3-sandbox' }).PSChildName
    wslconfig = Get-Content -Raw "$env:USERPROFILE\.wslconfig"
    path      = [Environment]::GetEnvironmentVariable('Path', 'User')
    task      = (Export-ScheduledTask -TaskName 't3-sandbox') -replace '<Date>.*</Date>', ''
    files     = Get-ChildItem -Recurse -File $dir | Get-FileHash | ForEach-Object { "$($_.Path) $($_.Hash)" }
    systemd   = Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat
    distroCfg = Invoke-InDistro sh -c 'cat /etc/wsl.conf /home/agent/.config/t3-sandbox/config; dpkg-query -W t3-sandbox'
  } | ConvertTo-Json
}

# The runner has no distro yet, so the .wslconfig change mustn't come with a
# warning that WSL is running.
Invoke-Install | Tee-Object -Variable first
Assert (-not ($first -match 'WSL is running')) 'with no distro running, setup doesn''t say WSL is running'
Assert ((Invoke-InDistro cat /proc/1/comm) -eq 'systemd') 'systemd runs the distro'
Assert ((Invoke-Checked $wsl -d t3-sandbox --exec id -un) -eq 'agent') 'agent is the default user'
Assert ((Invoke-InDistro cat /sys/class/net/eth0/mtu) -eq '1340') 'eth0 MTU is 1340'
Assert ((Invoke-InDistro cat /home/agent/.config/t3-sandbox/config) -match "^T3_SANDBOX_NAME=$($env:COMPUTERNAME.ToLower())-win-sandbox$") 'the config names the sandbox'
Assert ((Invoke-Checked "$dir\bin\t3-sandbox.cmd" version) -match '^t3-sandbox ') 'the t3-sandbox command reaches the distro'
# Byte for byte, apart from a Windows checkout's CRs and the line end that
# piping appends: piping can also add a BOM and CRs, which must not arrive.
$sent = ((Get-Content -Raw "$root\windows\distro-setup.sh") -replace "`r", '') + "`n"
$sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($sent))) -replace '-', ''
if ((Invoke-InDistro sha256sum /var/tmp/t3-sandbox-setup.sh) -notmatch "^$sha ") {
  Invoke-InDistro sh -c 'head -c 32 /var/tmp/t3-sandbox-setup.sh | od -c; tail -c 32 /var/tmp/t3-sandbox-setup.sh | od -c'
}
Assert ((Invoke-InDistro sha256sum /var/tmp/t3-sandbox-setup.sh) -match "^$sha ") 'distro-setup.sh reaches the distro intact'

$before = Get-State
Invoke-Install
$after = Get-State
if ($before -ne $after) {
  Write-Host "before: $before"
  Write-Host "after: $after"
}
Assert ($before -eq $after) 'a second run changes nothing'

# The tray's Update, with nothing new on the Windows side: it upgrades the
# distro's package only, which changes nothing here either.
Invoke-Checked powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\windows\install.ps1" -SetupOnly -Update
Assert ($before -eq (Get-State)) 'an update with nothing new changes nothing'

# Task Scheduler's default skips a task on battery; both tasks share settings.
$settings = ([xml](Export-ScheduledTask -TaskName 't3-sandbox')).Task.Settings
Assert ($settings.DisallowStartIfOnBatteries -eq 'false' -and $settings.StopIfGoingOnBatteries -eq 'false') 'the tasks run on battery'

# A run interrupted while it changes wsl.conf must still restart the distro
# when retried. Here the run fails at the restart marker, made unwritable,
# which is the step that brackets the wsl.conf write. And a config whose last
# line has no newline must keep that line whole.
$init = Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat
Invoke-InDistro sh -c "sed -i '/^default=/d' /etc/wsl.conf && rm -f /var/lib/t3-sandbox/wsl-conf-pending && chattr +i /var/lib/t3-sandbox"
Invoke-InDistro sh -c "printf 'T3_SANDBOX_POOL_SIZE=40GiB' > /home/agent/.config/t3-sandbox/config"
$failed = $false
try { Invoke-Install } catch { $failed = $true }
Assert $failed 'the interrupted run fails'
Invoke-InDistro chattr -i /var/lib/t3-sandbox
Invoke-Install
Assert ((Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat) -ne $init) 'a retry restarts the distro for the wsl.conf change'
$init = Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat
Invoke-Install
Assert ((Invoke-InDistro cut -d ' ' -f 22 /proc/1/stat) -eq $init) 'the run after that restart doesn''t restart again'
$config = Invoke-InDistro cat /home/agent/.config/t3-sandbox/config
Assert (($config -match '^T3_SANDBOX_POOL_SIZE=40GiB$') -and ($config -match '^T3_SANDBOX_NAME=')) 'settings are added on a line of their own'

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
