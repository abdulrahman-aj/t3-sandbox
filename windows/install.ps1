# Sets up t3-sandbox on Windows 11: WSL, a Debian distro that runs the Linux
# package, a task that starts it at boot and keeps the PC awake, and a
# t3-sandbox command. Design: docs/windows.md.
#
#   irm https://abdulrahman-aj.github.io/t3-sandbox/install.ps1 | iex
#
# Every step checks before it changes anything, so running it again repairs
# and updates. It asks for one UAC approval, and if turning on Virtual Machine
# Platform needs a restart, a one-time task resumes it at the next logon.
[CmdletBinding()]
param(
  # Folder for the distro's disk, such as D:\WSL\t3-sandbox. Default: under
  # %LOCALAPPDATA%\wsl. Read only when the distro is first installed.
  [string]$Location,
  # Set everything up, but ask nothing and start nothing: no sign-ins, no
  # boot task start, no `t3-sandbox up`. For CI and testing.
  [switch]$SetupOnly,
  # Internal: the tray's Update, which runs the newest install.ps1 from Pages
  # with this. When only the distro's package changed, it upgrades that and
  # runs `t3-sandbox up`, with no Windows prompt and no boot task restart.
  [switch]$Update,
  # Internal: the SID of the user who started setup, passed to the elevated
  # copy, which then pauses before its window closes.
  [string]$Owner
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue' # Windows PowerShell's progress bar slows downloads tenfold.

$site = 'https://abdulrahman-aj.github.io/t3-sandbox'
$files = 'install.ps1', 'uninstall.ps1', 'keep-running.ps1', 'distro-setup.sh', 't3-sandbox.cmd', 'tray.ps1'
$dir = Join-Path $env:LOCALAPPDATA 't3-sandbox'
$distro = 't3-sandbox'
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
# The WSL release this was tested with. Older ones are upgraded to it; newer
# ones are left alone.
$wslVersion = [version]'3.0.5'
$wslMsi = 'https://github.com/microsoft/WSL/releases/download/3.0.5/wsl.3.0.5.0.x64.msi'
$wslMsiSha256 = '2313EFC5873E3F8552F42E77F950FABD913C0289078FA89D2100F3421A525EAA'
$env:WSL_UTF8 = '1'
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
# conhost's --headless gives the tray's PowerShell a console that never
# shows, which -WindowStyle Hidden can't promise when Windows Terminal is the
# default console.
$trayArgs = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dir\tray.ps1`""

function Write-Step([string]$text) { Write-Host "==> $text" -ForegroundColor Cyan }

# Native commands: fail on a non-zero exit. Under 'Stop', a native command's
# stderr would end the script when output is redirected, as in CI, so these
# relax it while the command runs. Plain functions, so `-d` and the like pass
# through in $args instead of binding as parameters.
# The rest of $args goes through @(...) because `$exe, $rest = $args` makes
# $rest a string when one argument is left, and splatting a string passes it
# one character per argument.
function Invoke-Native {
  $exe = $args[0]; $rest = @($args | Select-Object -Skip 1)
  $ErrorActionPreference = 'Continue'
  & $exe @rest
  if ($LASTEXITCODE -ne 0) { throw "$exe $($rest -join ' ') failed with exit code $LASTEXITCODE" }
}

# Pipes TEXT to a shell COMMAND in the distro as USER. Windows PowerShell
# ends the text with CRLF, and starts it with a UTF-8 BOM when the console's
# input code page is UTF-8 (as on GitHub's runner, or with Windows' UTF-8
# setting), so the shell strips both first.
function Send-Distro([string]$text, [string]$user, [string]$command) {
  $ErrorActionPreference = 'Continue'
  $text | & $wsl -d $distro -u $user --exec sh -c "sed '1s/^\xef\xbb\xbf//' | tr -d '\r' | $command"
  if ($LASTEXITCODE -ne 0) { throw "$command in $distro failed with exit code $LASTEXITCODE" }
}

# Its output, or nothing if it fails.
function Get-NativeOutput {
  $exe = $args[0]; $rest = @($args | Select-Object -Skip 1)
  $ErrorActionPreference = 'Continue'
  $out = & $exe @rest 2>$null
  if ($LASTEXITCODE -eq 0) { ($out -join "`n").Trim() }
}

function Test-Admin {
  ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# The files this script uses go to $dir, so the elevated copy, the resume
# task and the boot task can run them. From a checkout, they're the files
# beside this script; from `irm | iex`, the same release's files on Pages.
function Copy-SetupFile {
  New-Item -ItemType Directory -Force (Join-Path $dir 'bin') | Out-Null
  foreach ($file in $files) {
    $target = Join-Path $dir $file
    if ($PSCommandPath -and (Split-Path $PSCommandPath) -eq $dir) { continue }
    if ($PSCommandPath) {
      Copy-Item (Join-Path $PSScriptRoot $file) $target -Force
    } else {
      Invoke-WebRequest -UseBasicParsing -Uri "$site/windows/$file" -OutFile $target
    }
  }
  Copy-Item (Join-Path $dir 't3-sandbox.cmd') (Join-Path $dir 'bin\t3-sandbox.cmd') -Force
}

function Get-Distro {
  Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
    Where-Object { $_.GetValue('DistributionName') -eq $distro }
}

# The running distros, or $null when that can't be told. With no distro
# registered, none can run. Otherwise the asking goes through System32's
# wsl.exe when the MSI's isn't there, since that stub also reaches a Store
# (MSIX) or built-in WSL, whose distros an MSI install would stop too.
function Get-RunningDistro {
  if (-not (Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue)) { return , @() }
  $exe = if (Test-Path $wsl) { $wsl } else { "$env:SystemRoot\System32\wsl.exe" }
  if (-not (Test-Path $exe)) { return $null }
  $ErrorActionPreference = 'Continue'
  $out = & $exe --list --running --quiet 2>$null
  if ($LASTEXITCODE -ne 0) { return $null }
  return , @($out | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# A command in the distro, as `wsl.exe --exec`, with no shell in between.
function Invoke-Distro { $user = $args[0]; $rest = @($args | Select-Object -Skip 1); Invoke-Native $wsl -d $distro -u $user --exec @rest }
function Get-DistroOutput { $user = $args[0]; $rest = @($args | Select-Object -Skip 1); Get-NativeOutput $wsl -d $distro -u $user --exec @rest }

function Merge-WslConfig([hashtable]$want) {
  $path = Join-Path $env:USERPROFILE '.wslconfig'
  $lines = [Collections.Generic.List[string]]::new()
  if (Test-Path $path) { [IO.File]::ReadAllLines($path) | ForEach-Object { $lines.Add($_) } }
  $changes = @()
  foreach ($section in $want.Keys) {
    foreach ($key in $want[$section].Keys) {
      $value = $want[$section][$key]
      # Find the section, then the key within it.
      $start = -1; $end = $lines.Count; $at = -1
      for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[(.+)\]\s*$') {
          if ($start -ge 0) { $end = $i; break }
          if ($Matches[1].Trim() -eq $section) { $start = $i }
        } elseif ($start -ge 0 -and $lines[$i] -match "^\s*$key\s*=\s*(.*?)\s*$") {
          $at = $i; $old = $Matches[1]
        }
      }
      if ($at -ge 0) {
        if ($old -eq $value) { continue }
        $lines[$at] = "$key=$value"
        $changes += "[$section] $key=$value (was $old)"
      } else {
        if ($start -lt 0) { $lines.Add("[$section]"); $start = $lines.Count - 1; $end = $lines.Count }
        # After the section's last setting, not the blank lines before the next.
        while ($end - 1 -gt $start -and -not $lines[$end - 1].Trim()) { $end-- }
        $lines.Insert($end, "$key=$value")
        $changes += "[$section] $key=$value"
      }
    }
  }
  if ($changes) {
    [IO.File]::WriteAllLines($path, $lines, (New-Object System.Text.UTF8Encoding $false))
    $changes | ForEach-Object { Write-Host "    $path`: $_" }
  }
  return [bool]$changes
}

# Adds $dir\bin to the user's PATH, keeping the registry value's type so
# entries such as %USERPROFILE%\bin still expand, then tells Explorer, so new
# terminals see it.
function Add-ToPath([string]$folder) {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
  $path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
  if (($path -split ';') -contains $folder) { return }
  $key.SetValue('Path', ((@($path -split ';') + $folder | Where-Object { $_ }) -join ';'), 'ExpandString')
  Add-Type -Namespace T3Sandbox -Name Env -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern System.IntPtr SendMessageTimeout(System.IntPtr hWnd, uint msg, System.UIntPtr wParam, string lParam, uint flags, uint timeout, out System.UIntPtr result);
'@
  $result = [UIntPtr]::Zero
  [void][T3Sandbox.Env]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
  Write-Host "    added $folder to your PATH"
}

# For both tasks. No time limit: the boot task runs until shutdown, and Task
# Scheduler stops tasks after 3 days by default. Its default also keeps a
# task from starting, or stops it, on battery, which would skip a laptop's
# resume or boot start.
function Get-TaskSetting {
  New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
}

# Which keep-running.ps1 the boot task runs, or runs when it next starts, for
# the tray's Update (Install-PackageOnly).
function Save-TaskCode {
  (Get-FileHash (Join-Path $dir 'keep-running.ps1')).Hash | Set-Content (Join-Path $dir 'keep-running.started')
}

# (Re)starts the boot task and waits up to SECONDS for it to log that it
# started the distro. keep-running.ps1 starts it at once when WSL works and
# keeps retrying when it doesn't, so that long without success means it
# can't. Only log written after the start counts, so neither an earlier
# run's line nor Task Scheduler's state, which races with the start, can
# decide it. A log shorter than before is a new one, which keep-running.ps1
# starts when the old one grows past 1 MB.
function Invoke-BootTask([int]$seconds = 90) {
  # A run that survives the stop could log the start line itself. That says
  # nothing about the logon type, so it ends setup rather than falling back.
  Stop-ScheduledTask -TaskName 't3-sandbox'
  $until = (Get-Date).AddSeconds(5)
  while ((Get-ScheduledTask -TaskName 't3-sandbox').State -eq 'Running') {
    if ((Get-Date) -gt $until) { throw 'The t3-sandbox task didn''t stop. End it in Task Scheduler, then run setup again.' }
    Start-Sleep -Seconds 1
  }
  $log = Join-Path $dir 'keep-running.log'
  $offset = if (Test-Path $log) { (Get-Item $log).Length } else { 0 }
  try { Start-ScheduledTask -TaskName 't3-sandbox' } catch { Write-Warning $_; return $false }
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $deadline) {
    try {
      $stream = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite, Delete')
      try {
        if ($stream.Length -lt $offset) { $offset = 0 }
        [void]$stream.Seek($offset, 'Begin')
        if ((New-Object IO.StreamReader $stream).ReadToEnd() -match '(?m)^\S+ started t3-sandbox\r?$') { return $true }
      } finally { $stream.Dispose() }
    } catch [IO.IOException] { Write-Verbose "no log to read yet: $_" } # or mid-write
    Start-Sleep -Seconds 2
  }
  return $false
}

# Prompts only when a person is there to answer.
function Read-Answer([string]$prompt) {
  if ($SetupOnly) { return '' }
  Read-Host $prompt
}

# Global to every distro. memory: WSL's default of half the RAM leaves the
# sandbox less than its 16 GiB limit on a 32 GiB PC. The rest keep the
# sandbox running with nothing attached and let it run KVM.
function Sync-WslConfig([int]$ramGiB) {
  Write-Step 'Checking .wslconfig'
  $memory = [math]::Max([math]::Floor($ramGiB / 2), $ramGiB - 8)
  $wslconfigChanged = Merge-WslConfig @{
    wsl2    = [ordered]@{ memory = "${memory}GB"; nestedVirtualization = 'true'; vmIdleTimeout = '-1' }
    general = [ordered]@{ instanceIdleTimeout = '-1' }
  }
  # Applying it needs `wsl --shutdown`, which would stop the user's other
  # distros too, so that's left to them or the next restart.
  # Not @(...): that would wrap an empty list in one more. Unknown ($null)
  # counts 0, which skips only the warning.
  if ($wslconfigChanged -and (Get-RunningDistro).Count) {
    Write-Warning 'WSL is running, so these settings apply after the next Windows restart or `wsl --shutdown` (which stops every distro).'
  }
}

# Whether the distro has /dev/kvm, which `t3-sandbox up` needs.
function Test-DistroKvm {
  $ErrorActionPreference = 'Continue'
  & $wsl -d $distro -u root --exec test -c /dev/kvm 2>$null
  $LASTEXITCODE -eq 0
}

# WSL gives the distro /dev/kvm only with nestedVirtualization=true
# (Sync-WslConfig), and only once a `wsl --shutdown` or a Windows restart
# applies it. The shutdown stops every distro, so it's asked first, as for
# the WSL install. Returns whether `up` may run: it never runs without KVM.
function Confirm-Kvm {
  if (Test-DistroKvm) { return $true }
  $running = Get-RunningDistro
  $which = if ($null -eq $running) { 'every running distro' } else { "every running distro ($($running -join ', '))" }
  Write-Host "    The distro has no /dev/kvm yet. WSL turns on nested virtualization only after ``wsl --shutdown``, which stops $which."
  if ((Read-Answer 'Run wsl --shutdown now? [y/N]') -notmatch '^[yY]') {
    Write-Host ''
    Write-Host 'Setup stopped before `t3-sandbox up`. Run `wsl --shutdown` (or restart Windows), then run setup again; it picks up where it stopped.'
    return $false
  }
  Invoke-Native $wsl --shutdown | Out-Null
  # The shutdown also stopped the distro that the boot task keeps running.
  # Its keep-running.ps1 outlives the shutdown and finds the distro running
  # again once something starts it, as Test-DistroKvm below does, so the
  # restart is only for a clean log line. Only when elevated: the task is an
  # admin's, so Stop-ScheduledTask throws for the tray's unelevated -Update.
  if ((Test-Admin) -and (Get-ScheduledTask -TaskName 't3-sandbox' -ErrorAction SilentlyContinue)) {
    if (-not (Invoke-BootTask)) { Write-Warning "The start-at-boot task couldn't start the distro again; see $dir\keep-running.log." }
  }
  if (Test-DistroKvm) { return $true }
  throw 'The distro still has no /dev/kvm after `wsl --shutdown`. Check that .wslconfig has nestedVirtualization=true under [wsl2] and that virtualization is on in the firmware.'
}

# Runs distro-setup.sh, which also upgrades the package.
function Install-Distro {
  Write-Step 'Setting up the distro'
  # Copied in, since automount is off; /var/tmp because /tmp is a tmpfs that
  # goes if the distro stops between the two calls. Dropping CRs also undoes
  # a Windows checkout's line endings.
  Send-Distro (Get-Content -Raw (Join-Path $dir 'distro-setup.sh')) root 'cat > /var/tmp/t3-sandbox-setup.sh'
  $computer = $env:COMPUTERNAME.ToLower()
  $code = 0
  try { Invoke-Distro root bash /var/tmp/t3-sandbox-setup.sh $computer } catch { $code = $LASTEXITCODE }
  if ($code -notin 0, 100) { throw "Setting up the distro failed with exit code $code." }
  if ($code -eq 100) {
    # systemd and the default user take effect only when the distro starts.
    Write-Host "    restarting $distro for its new wsl.conf"
    Invoke-Native $wsl --terminate $distro
  }
}

# The tray icon (tray.ps1) starts at each logon of this user. CreateSubKey
# opens the Run key, or creates it in a profile that has none yet.
function Register-Tray {
  $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Run')
  $key.SetValue('t3-sandbox-tray', "conhost.exe $trayArgs")
  $key.Close()
}

# Restarts the tray icon, so it runs the files just copied. Only from a
# process that isn't elevated: the tray, and the terminals it opens, would
# run elevated too.
function Invoke-Tray {
  Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.CommandLine -like "*$dir\tray.ps1*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Process conhost.exe -ArgumentList $trayArgs
}

# The tray's Update, when the Windows side needs nothing new: no WSL
# install, no task to register, and the keep-running.ps1 that the boot task
# runs (Save-TaskCode): a new one takes effect only when a full setup
# restarts the task. Not the one in $dir, which a full setup cancelled at
# its Windows prompt has already replaced. Then the distro's package and
# `up` are all there is, and neither needs an administrator. Sets
# $script:packageOnly when it did that; not a return value, for the reason
# Install-Sandbox gives.
function Install-PackageOnly {
  $started = Get-Content (Join-Path $dir 'keep-running.started') -ErrorAction SilentlyContinue
  Copy-SetupFile
  $wslOk = (Test-Path $wsl) -and [version](Get-Item $wsl).VersionInfo.ProductVersion -ge $wslVersion
  $task = Get-ScheduledTask -TaskName 't3-sandbox' -ErrorAction SilentlyContinue
  if (-not ($wslOk -and (Get-Distro) -and $task -and $started -eq (Get-FileHash (Join-Path $dir 'keep-running.ps1')).Hash)) {
    Write-Host 'The Windows side changed too, so setup runs in full.'
    return
  }
  Sync-WslConfig ([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB))
  Install-Distro
  Register-Tray
  if (-not $SetupOnly) {
    if (Confirm-Kvm) {
      Write-Step 'Running t3-sandbox up'
      Invoke-Distro agent t3-sandbox up --no-prompt
    }
    if (-not (Test-Admin)) { Invoke-Tray }
  }
  $script:packageOnly = $true
}

# Sets $script:exitCode to 3010 when Windows must restart. Not a return
# value: capturing the function's output would take the terminal away from
# the native commands it runs, such as the sign-in prompts.
function Install-Sandbox {
  if ([Environment]::OSVersion.Version.Build -lt 22000) {
    throw 't3-sandbox needs Windows 11: WSL''s nestedVirtualization and vmIdleTimeout settings work only there.'
  }

  if ($Update) {
    Install-PackageOnly
    if ($script:packageOnly) { return }
  }

  # Not elevated: fetch the files and relaunch elevated, once.
  if (-not (Test-Admin)) {
    Copy-SetupFile
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$dir\install.ps1`"", '-Owner', $me.User.Value)
    if ($Location) { $argList += '-Location', "`"$Location`"" }
    if ($SetupOnly) { $argList += '-SetupOnly' }
    Write-Host 'Setup continues in a new window, after you approve the Windows prompt.'
    $script:exitCode = (Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -PassThru).ExitCode
    if ($script:exitCode -eq 0 -and -not $SetupOnly) { Invoke-Tray }
    return
  }

  # Elevated from here: a relaunch, the resume task, or a direct run.
  # WSL distros belong to one Windows user, so setup must run as the user who
  # started it, not an admin account that approved the prompt.
  if ($Owner -and $Owner -ne $me.User.Value) {
    throw 'The Windows prompt was approved with another account. Run setup from an account that is an administrator.'
  }
  if (-not $Owner) { Copy-SetupFile }
  Unregister-ScheduledTask -TaskName 't3-sandbox-resume' -Confirm:$false -ErrorAction SilentlyContinue

  Write-Step 'Checking this PC'
  if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw "t3-sandbox needs an x64 PC; this is $env:PROCESSOR_ARCHITECTURE." }
  $cs = Get-CimInstance Win32_ComputerSystem
  $ramGiB = [math]::Round($cs.TotalPhysicalMemory / 1GB)
  if ($ramGiB -lt 16) { throw "t3-sandbox needs at least 16 GiB of RAM; this PC has $ramGiB GiB." }
  # With the hypervisor running, Windows reports firmware virtualization as off.
  $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
  if (-not ($cs.HypervisorPresent -or $cpu.VirtualizationFirmwareEnabled)) {
    throw 'Virtualization is off in the firmware. Turn on Intel VT-x or AMD-V (SVM) in the BIOS/UEFI settings, then run setup again.'
  }
  $drive = if ($Location) { Split-Path -Qualifier $Location } else { $env:SystemDrive }
  $freeGiB = [math]::Floor((Get-PSDrive $drive.TrimEnd(':')).Free / 1GB)
  if (-not (Get-Distro) -and $freeGiB -lt 20) { throw "t3-sandbox needs at least 20 GiB free on $drive; it has $freeGiB GiB." }

  # A dual-boot PC's clock can be hours off after Linux set it (Linux keeps
  # the hardware clock in UTC, Windows in local time), and on manual start
  # the time service may never correct it. A wrong clock makes apt reject
  # Debian's signed indexes and breaks TLS in the sandbox.
  Write-Step 'Syncing the clock'
  if ((Get-Service w32time).StartType -ne 'Automatic') { Set-Service w32time -StartupType Automatic }
  Start-Service w32time
  $synced = $false
  for ($i = 0; $i -lt 3 -and -not $synced; $i++) {
    $synced = $null -ne (Get-NativeOutput w32tm.exe /resync /force)
    if (-not $synced) { Start-Sleep -Seconds 3 }
  }
  if (-not $synced) { Write-Warning 'Couldn''t sync the clock with time.windows.com. If downloads fail with certificate errors, check the time.' }

  # The MSI, not `wsl --install`, which does nothing when run without a
  # desktop session, or the Store, which may need a sign-in.
  Write-Step 'Checking WSL'
  $restartFor = @()
  $installed = if (Test-Path $wsl) { [version](Get-Item $wsl).VersionInfo.ProductVersion } else { $null }
  if (-not $installed -or $installed -lt $wslVersion) {
    Write-Host "    installing WSL $wslVersion"
    $msi = Join-Path $env:TEMP 'wsl.x64.msi'
    Invoke-WebRequest -UseBasicParsing -Uri $wslMsi -OutFile $msi
    if ((Get-FileHash $msi -Algorithm SHA256).Hash -ne $wslMsiSha256) { Remove-Item $msi; throw "The WSL download doesn't match its checksum." }
    # The install stops the WSL service, which ends every running distro.
    # Asked right before it, after the download, and also when it can't be
    # told whether any run.
    $running = Get-RunningDistro
    if ($null -eq $running -or $running.Count) {
      $which = if ($null -eq $running) { 'any running distros (setup couldn''t check which run)' } else { "these running distros: $($running -join ', ')" }
      Write-Host "    Installing WSL $wslVersion stops $which."
      if ((Read-Answer 'Install it now? [y/N]') -notmatch '^[yY]') {
        Remove-Item $msi
        throw "WSL wasn't installed. Run setup again when the running distros can stop."
      }
    }
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
    Remove-Item $msi
    if ($p.ExitCode -notin 0, 3010) { throw "Installing WSL failed with exit code $($p.ExitCode)." }
    if ($p.ExitCode -eq 3010) { $restartFor += 'finish installing WSL' }
  }

  # WSL 2 runs on Virtual Machine Platform, off on a clean Windows 11. It
  # makes the hypervisor start with Windows, hence the restart.
  $vmp = (Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform).State
  if ($vmp -eq 'Disabled') {
    Write-Step 'Turning on Virtual Machine Platform'
    $p = Start-Process dism.exe -ArgumentList '/online /enable-feature /featurename:VirtualMachinePlatform /all /norestart /quiet' -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -notin 0, 3010) { throw "Turning on Virtual Machine Platform failed with exit code $($p.ExitCode)." }
    $vmp = (Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform).State
  }
  if ($vmp -ne 'Enabled') { $restartFor += 'finish turning on Virtual Machine Platform' }
  if ($restartFor) {
    # Runs elevated at the next logon with no prompt, because an admin
    # registered it. It deletes itself first thing.
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$dir\install.ps1`" -Owner $($me.User.Value)"
    if ($Location) { $argList += " -Location `"$Location`"" }
    if ($SetupOnly) { $argList += ' -SetupOnly' }
    Register-ScheduledTask -TaskName 't3-sandbox-resume' -Force `
      -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argList) `
      -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $me.Name) -Settings (Get-TaskSetting) `
      -Principal (New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Highest) | Out-Null
    Write-Host ''
    Write-Host "Windows needs to restart to $($restartFor -join ' and ')."
    Write-Host 'Setup continues by itself after you log back in.'
    if ((Read-Answer 'Restart now? [y/N]') -match '^[yY]') { Restart-Computer -Force }
    $script:exitCode = 3010
    return
  }
  if (-not $cs.HypervisorPresent) {
    throw 'Virtual Machine Platform is on, but the hypervisor isn''t running. If `bcdedit` shows hypervisorlaunchtype Off, set it to Auto and restart.'
  }

  Sync-WslConfig $ramGiB

  if (-not (Get-Distro)) {
    Write-Step "Installing Debian as the $distro distro"
    $installArgs = @('--install', '--distribution', 'Debian', '--name', $distro, '--no-launch', '--web-download')
    if ($Location) { $installArgs += '--location', $Location }
    Invoke-Native $wsl @installArgs
  }

  Install-Distro

  # As on a Linux host, `up` copies the distro's Git identity and GitHub
  # login into the sandbox. Copied from Windows when it has them; otherwise
  # asked for once.
  Write-Step 'Checking your Git identity and GitHub login'
  $hasGit = [bool](Get-Command git -ErrorAction SilentlyContinue)
  foreach ($key in 'user.name', 'user.email') {
    $value = if ($hasGit) { Get-NativeOutput git config --global $key } else { '' }
    $current = Get-DistroOutput agent git config --global $key
    if (-not $value -and -not $current) { $value = Read-Answer "Git $key for commits from the sandbox" }
    if ($value -and $value -ne $current) { Invoke-Distro agent git config --global $key $value }
  }
  $token = if (Get-Command gh -ErrorAction SilentlyContinue) { Get-NativeOutput gh auth token } else { '' }
  $copied = $false
  if ($token) {
    # gh in the distro checks the token's scopes, and may refuse one that
    # Windows' gh accepts, such as a GH_TOKEN without read:org.
    try {
      Send-Distro $token agent 'gh auth login --hostname github.com --with-token'
      Invoke-Distro agent gh auth setup-git
      $copied = $true
    } catch { Write-Warning "The distro's gh refused Windows' GitHub login: $_" }
  }
  if (-not $copied -and -not $SetupOnly -and $null -eq (Get-DistroOutput agent gh auth token)) {
    Write-Host '    Sign in to GitHub with the code below:'
    Invoke-Distro agent gh auth login --hostname github.com --git-protocol https --web
  }

  Write-Step 'Adding the t3-sandbox command and tray icon'
  Add-ToPath (Join-Path $dir 'bin')
  Register-Tray

  Write-Step 'Checking the start-at-boot task'
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\keep-running.ps1`""
  $task = Get-ScheduledTask -TaskName 't3-sandbox' -ErrorAction SilentlyContinue
  if (-not $task) {
    # A task that runs before anyone logs in. S4U needs no password and works
    # with PIN-only accounts; it lacks network credentials, which the
    # sandbox doesn't use. A refusal goes to the fallbacks below.
    try {
      $task = Register-ScheduledTask -TaskName 't3-sandbox' -Action $action -Settings (Get-TaskSetting) `
        -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Principal (New-ScheduledTaskPrincipal -UserId $me.Name -LogonType S4U -RunLevel Limited)
    } catch {
      if ($SetupOnly) { throw }
      Write-Warning "Task Scheduler refused a start-at-boot task without a password: $_"
    }
  }
  if ($SetupOnly) {
    if ($task -and $task.State -ne 'Running') { Save-TaskCode }
  } else {
    # Whether the task, new or left by an earlier run, starts the distro.
    # Restarted even when it runs, since only a start's log shows that. Task
    # Scheduler runs a started task under its logon type, as at boot.
    $type = if ($task) { [string]$task.Principal.LogonType } else { 'S4U' }
    $ok = $false
    if ($task) { $ok = Invoke-BootTask }
    # The fallbacks docs/windows.md lists: a stored password, then at logon.
    if (-not $ok -and $type -eq 'S4U') {
      Write-Warning 'The start-at-boot task couldn''t start WSL without a password.'
      $password = Read-Host -AsSecureString "Windows password for $($me.Name), stored by Task Scheduler (empty: start the sandbox when you log in instead)"
      $plain = (New-Object System.Net.NetworkCredential '', $password).Password
      if ($plain) {
        $registered = $false
        try {
          Register-ScheduledTask -TaskName 't3-sandbox' -Force -Action $action -Settings (Get-TaskSetting) `
            -Trigger (New-ScheduledTaskTrigger -AtStartup) -User $me.Name -Password $plain | Out-Null
          $registered = $true
        } catch { Write-Warning $_ }
        # Outside the try: a task that won't stop must end setup, not fall back.
        if ($registered) { $ok = Invoke-BootTask }
      }
    }
    if (-not $ok -and $type -ne 'Interactive') {
      Register-ScheduledTask -TaskName 't3-sandbox' -Force -Action $action -Settings (Get-TaskSetting) `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $me.Name) `
        -Principal (New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Limited) | Out-Null
      $ok = Invoke-BootTask
      Write-Warning 'The sandbox will start when you log in, not at boot.'
    }
    if ($ok) { Save-TaskCode } else { Write-Warning "The start-at-boot task couldn't start the distro; see $dir\keep-running.log." }
  }

  if (-not $SetupOnly) {
    if (-not (Confirm-Kvm)) { return }
    Write-Step 'Running t3-sandbox up'
    Invoke-Distro agent t3-sandbox up --no-prompt
    Write-Host ''
    Write-Host 'Done. In a new terminal, `t3-sandbox` works as on Linux: shell, doctor, limits, pair, snapshot.'
    # A relaunch's parent starts the tray; an elevated tray would open
    # elevated terminals.
    if (-not $Owner) { Write-Host 'The tray icon starts when you next log in.' }
  }
}

$exitCode = 0
$packageOnly = $false
try {
  Install-Sandbox
} catch {
  Write-Host ''
  Write-Host "Setup stopped: $_" -ForegroundColor Red
  Write-Host 'Fix that and run setup again; it picks up where it stopped.'
  $exitCode = 1
}
# The elevated copy runs in a window of its own, which would close at once.
if ($Owner) { Read-Host 'Press Enter to close' | Out-Null }
# From `irm | iex`, exit would close the user's PowerShell.
if ($PSCommandPath) { exit $exitCode }
