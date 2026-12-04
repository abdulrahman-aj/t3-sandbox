# The t3-sandbox tray icon on Windows: whether the sandbox runs, whether
# t3-sandbox has an update or doctor found a problem, and a menu to act on
# them. install.ps1 starts it at each logon from the user's Run key. It's a
# script of its own because keep-running.ps1 runs in session 0, before
# logon, where no icon can show. host/tray.py is the Linux one; both read
# `t3-sandbox _status` (host/status.sh), here from the distro.
#
# Logs errors to tray.log beside it.

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$site = 'https://abdulrahman-aj.github.io/t3-sandbox'
$distro = 't3-sandbox'
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
$env:WSL_UTF8 = '1'
$log = Join-Path $PSScriptRoot 'tray.log'
# Seconds. _status is cheap: it reads a cached release check. doctor can take
# about 95 seconds of retries, so it runs rarely, in the background, and
# sooner after a failure, which may be a sandbox that was still starting.
$statusEvery = 60
$doctorAfterStart = 120
$doctorEvery = 6 * 3600
$doctorRetry = 1800

# One per logon session; a restart by install.ps1 ends the old one first.
$first = $false
$mutex = New-Object Threading.Mutex($true, 'Local\t3-sandbox-tray', [ref]$first)
if (-not $first) { exit }

function Add-LogLine([string]$message) {
  if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Remove-Item $log }
  Add-Content -Path $log -Value "$(Get-Date -Format s) $message"
}

# Without this, Windows reports the small icon size at 96 DPI and stretches
# the icon on a scaled display, such as 32 pixels at 4K.
Add-Type -Namespace T3Sandbox -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][T3Sandbox.Dpi]::SetProcessDPIAware()

# The Linux tray's icon (package/icons): a "T3" tile with a status badge,
# or grey with none while stopped. Drawn rather than shipped, so there's no
# icon file to fetch, at the system's small icon size. Coordinates are the
# SVGs' 22-unit grid.
function ConvertTo-Icon([string]$badge) {
  $n = [Windows.Forms.SystemInformation]::SmallIconSize.Width
  $s = $n / 22
  $bitmap = New-Object Drawing.Bitmap $n, $n
  $graphics = [Drawing.Graphics]::FromImage($bitmap)
  $graphics.SmoothingMode = 'AntiAlias'
  $graphics.TextRenderingHint = 'AntiAliasGridFit'
  $tile, $ink = if ($badge) { '#e6e6e6', '#1a1820' } else { '#8c8c8c', '#3a3a3a' }
  $x = 2 * $s; $y = 3 * $s; $w = 18 * $s; $h = 16 * $s; $d = 7 * $s
  $path = New-Object Drawing.Drawing2D.GraphicsPath
  $path.AddArc($x, $y, $d, $d, 180, 90)
  $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
  $path.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
  $path.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
  $path.CloseFigure()
  $graphics.FillPath((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($tile))), $path)
  $font = New-Object Drawing.Font 'Segoe UI', (9 * $s), ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
  $format = New-Object Drawing.StringFormat
  $format.Alignment = 'Center'
  $format.LineAlignment = 'Center'
  $graphics.DrawString('T3', $font, (New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($ink))),
    [Drawing.RectangleF]::new($x, $y, $w, $h), $format)
  if ($badge) {
    $r = 3.3 * $s
    $graphics.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($badge))), (18.6 * $s - $r), (18.6 * $s - $r), (2 * $r), (2 * $r))
    $graphics.DrawEllipse((New-Object Drawing.Pen ([Drawing.ColorTranslator]::FromHtml('#1a1820')), (1.2 * $s)), (18.6 * $s - $r), (18.6 * $s - $r), (2 * $r), (2 * $r))
  }
  $graphics.Dispose()
  [Drawing.Icon]::FromHandle($bitmap.GetHicon())
}
$icons = @{
  ok      = ConvertTo-Icon '#2e9e4f'
  update  = ConvertTo-Icon '#2f7fd6'
  problem = ConvertTo-Icon '#d93b3b'
  stopped = ConvertTo-Icon ''
}

# Windows 11 hides a new tray icon under the ^ overflow, where an update
# would go unseen, so the tray puts its icon on the taskbar once. The setting
# is IsPromoted under the undocumented NotifyIconSettings key, whose subkey
# for an icon appears only after the icon first shows; ours is
# powershell.exe's with our tooltip. Only while IsPromoted is absent:
# Explorer writes it when the user moves the icon, so one they hid stays
# hidden. Explorer applies the change at once. Returns whether it found the
# subkey.
function Show-OnTaskbar {
  foreach ($key in Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction SilentlyContinue) {
    $values = Get-ItemProperty $key.PSPath
    if ($values.ExecutablePath -like '*\powershell.exe' -and $values.InitialTooltip -like 't3-sandbox*') {
      if ($null -eq $values.IsPromoted) { Set-ItemProperty $key.PSPath -Name IsPromoted -Value 1 -Type DWord }
      return $true
    }
  }
  return $false
}
$promoted = $false

$status = @{}
$doctorOk = $null # $null: not run since the sandbox last changed
$doctorRunning = $false
$doctorStale = $false # the sandbox changed while doctor ran
$doctorDue = (Get-Date).AddSeconds($doctorAfterStart)
$seen = $null # the sandbox as the last poll found it
$polling = $false
$nextPoll = Get-Date
# Work in flight, checked by the timer below, so the menu never waits on a
# command. Each is a hashtable with a Then scriptblock, which gets it back.
$jobs = New-Object Collections.ArrayList

# Runs a program with its window hidden and its output collected; Then gets
# the job with Code and Text set.
function Invoke-Background([string[]]$argv, [scriptblock]$then) {
  $process = New-Object Diagnostics.Process
  $process.StartInfo.FileName = $argv[0]
  $process.StartInfo.Arguments = ($argv | Select-Object -Skip 1) -join ' '
  $process.StartInfo.UseShellExecute = $false
  $process.StartInfo.CreateNoWindow = $true
  $process.StartInfo.RedirectStandardOutput = $true
  $process.StartInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
  try { [void]$process.Start() } catch {
    & $then @{ Code = 1; Text = "$_" }
    return
  }
  [void]$script:jobs.Add(@{ Process = $process; Output = $process.StandardOutput.ReadToEndAsync(); Then = $then })
}

function Show-Message([string]$title, [string]$text) {
  $tray.ShowBalloonTip(10000, $title, $text, [Windows.Forms.ToolTipIcon]::Info)
}

function Get-Line {
  $state = $script:status.state
  $lines = @(
    if (-not $state) { 'Checking the sandbox...' }
    elseif ($state -eq 'RUNNING') { 'The sandbox is running' }
    elseif ($state -eq 'missing') { 'No sandbox yet: run t3-sandbox up' }
    else { "The sandbox is $($state.ToLower())" }
  )
  if ($script:status.update -eq 'release') { $lines += "t3-sandbox $($script:status.latest) is out" }
  elseif ($script:status.update -eq 'up') { $lines += "t3-sandbox $($script:status.installed) is installed but not applied" }
  if ($script:doctorOk -eq $false) { $lines += 'Doctor found a problem' }
  $lines
}

function Show-State {
  $lines = Get-Line
  $tray.Icon = if ($script:status.state -ne 'RUNNING') { $icons.stopped }
  elseif ($script:doctorOk -eq $false) { $icons.problem }
  elseif ($script:status.update) { $icons.update }
  else { $icons.ok }
  # NotifyIcon refuses text over 63 characters.
  $text = "t3-sandbox`n$($lines -join "`n")"
  $tray.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
  $summary.Text = $lines -join ' - '
  $updateItem.Visible = [bool]$script:status.update
  $updateItem.Text = if ($script:status.update -eq 'release') { "Update to $($script:status.latest)" } else { 'Update (apply with t3-sandbox up)' }
}

function Read-Status([hashtable]$new) {
  $key = { param($h) ($h.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "`n" }
  $changed = (& $key $new) -ne (& $key $script:status)
  $script:status = $new
  # doctor's verdict is about the sandbox as it was: rerun it when it
  # starts, stops or gets another version.
  $now = "$($new.state) $($new.applied) $($new.installed)"
  if ($null -ne $script:seen -and $now -ne $script:seen) {
    $script:doctorDue = (Get-Date).AddSeconds(60)
    $script:doctorStale = $true
    if ($null -ne $script:doctorOk) { $script:doctorOk = $null; $changed = $true }
  }
  $script:seen = $now
  if ($changed) { Show-State }
  if ($new.state -eq 'RUNNING' -and -not $script:doctorRunning -and (Get-Date) -ge $script:doctorDue) { Invoke-Doctor }
}

# Asks the distro only while it runs: asking would start a distro that
# `wsl --shutdown` stopped.
function Request-Status {
  if ($script:polling) { return }
  $script:polling = $true
  Invoke-Background @($wsl, '--list', '--running', '--quiet') {
    param($job)
    if (($job.Text -split "`r?`n" | ForEach-Object { $_.Trim() }) -notcontains $distro) {
      $script:polling = $false
      Read-Status @{ state = 'stopped (WSL)' }
      return
    }
    Invoke-Background @($wsl, '-d', $distro, '--exec', 't3-sandbox', '_status') {
      param($job)
      $script:polling = $false
      $new = @{}
      if ($job.Code -eq 0) {
        foreach ($line in $job.Text -split "`n") { if ($line -match '^(\w+)=(.*)$') { $new[$Matches[1]] = $Matches[2].TrimEnd("`r") } }
      }
      Read-Status $new
    }
  }
}

function Invoke-Doctor {
  $script:doctorRunning = $true
  $script:doctorStale = $false
  Invoke-Background @($wsl, '-d', $distro, '--exec', 't3-sandbox', 'doctor') {
    param($job)
    $script:doctorRunning = $false
    # Its verdict is on the sandbox before the change, whose own check is
    # already due.
    if ($script:doctorStale) { return }
    $script:doctorOk = $job.Code -eq 0
    $script:doctorDue = (Get-Date).AddSeconds($(if ($script:doctorOk) { $doctorEvery } else { $doctorRetry }))
    Show-State
  }
}

# A visible PowerShell window that stays open until Enter. -EncodedCommand,
# so the command needs no quoting on the command line. When it closes, the
# status and doctor run again, to show what it changed.
function Open-Terminal([string]$command) {
  $text = "$command`nWrite-Host ''`nRead-Host 'Press Enter to close' | Out-Null"
  $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($text))
  $process = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded -PassThru
  [void]$script:jobs.Add(@{ Terminal = $process; Then = { $script:doctorDue = Get-Date; Request-Status } })
}

function Open-T3 {
  $url = $script:status.url
  if ($script:status.state -ne 'RUNNING') { return Show-Message 'The sandbox isn''t running' 'Run t3-sandbox up, or click Update when it shows.' }
  if (-not $url) { return Show-Message 'The sandbox isn''t on the tailnet yet' 'Run t3-sandbox up.' }
  # Whether this PC reaches the sandbox, which takes Tailscale on Windows.
  $client = New-Object Net.Sockets.TcpClient
  [void]$script:jobs.Add(@{
      Connect = $client.ConnectAsync(([Uri]$url).Host, 443); Client = $client; Url = $url; Deadline = (Get-Date).AddSeconds(5)
      Then    = {
        param($job)
        $ok = $job.Connect.Status -eq 'RanToCompletion'
        $job.Client.Dispose()
        if ($ok) { Start-Process $job.Url }
        else { Show-Message "Can't reach $($job.Url)" 'This PC couldn''t connect to the sandbox. Is Tailscale on here?' }
      }
    })
}

$tray = New-Object Windows.Forms.NotifyIcon
$menu = New-Object Windows.Forms.ContextMenuStrip
$summary = $menu.Items.Add('Checking the sandbox...')
$summary.Enabled = $false
$menu.Items.Add('Open T3', $null, { Open-T3 }) | Out-Null
$updateItem = $menu.Items.Add('Update', $null, {
    # The newest install.ps1 from Pages, as a user reruns it. -Update skips
    # the administrator prompt and the boot task restart when only the
    # distro's package changed.
    if ($script:status.update -eq 'release') { Open-Terminal "& ([scriptblock]::Create((Invoke-RestMethod '$site/install.ps1'))) -Update" }
    else { Open-Terminal "& '$wsl' -d $distro --exec t3-sandbox up --no-prompt" }
  })
$updateItem.Visible = $false
$menu.Items.Add('Doctor', $null, { Open-Terminal "& '$wsl' -d $distro --exec t3-sandbox doctor" }) | Out-Null
$menu.Items.Add('Pair a device', $null, {
    Invoke-Background @($wsl, '-d', $distro, '--exec', 't3-sandbox', 'pair') {
      param($job)
      $link = @($job.Text.Trim() -split "`r?`n")[-1]
      if ($job.Code -ne 0) { return Show-Message 'Couldn''t make a pairing link' $(if ($link) { $link } else { 'no output' }) }
      [Windows.Forms.Clipboard]::SetText($link)
      Show-Message 'Pairing link copied' 'Paste it into T3 on your device within 15 minutes.'
    }
  }) | Out-Null
$menu.Items.Add('-') | Out-Null
$menu.Items.Add('Quit', $null, { $tray.Visible = $false; [Windows.Forms.Application]::Exit() }) | Out-Null
$tray.ContextMenuStrip = $menu
$tray.Icon = $icons.stopped
$tray.Text = 't3-sandbox'
$tray.Visible = $true
# Left click opens the menu too; NotifyIcon only exposes that privately.
$tray.Add_MouseUp({
    if ($_.Button -eq 'Left') {
      [Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [Reflection.BindingFlags]'Instance, NonPublic').Invoke($tray, $null)
    }
  })

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({
    try {
      foreach ($job in @($script:jobs)) {
        if ($job.Process) {
          if (-not ($job.Output.IsCompleted -and $job.Process.HasExited)) { continue }
          $job.Code = $job.Process.ExitCode
          $job.Text = $job.Output.Result
        } elseif ($job.Terminal) {
          if (-not $job.Terminal.HasExited) { continue }
        } elseif (-not ($job.Connect.IsCompleted -or (Get-Date) -gt $job.Deadline)) { continue }
        $script:jobs.Remove($job)
        & $job.Then $job
      }
      if ((Get-Date) -ge $script:nextPoll) {
        $script:nextPoll = (Get-Date).AddSeconds($statusEvery)
        Request-Status
        if (-not $script:promoted) { $script:promoted = Show-OnTaskbar }
      }
    } catch { Add-LogLine "error: $_" }
  })
$timer.Start()
[Windows.Forms.Application]::Run()
$tray.Dispose()
$mutex.ReleaseMutex()
