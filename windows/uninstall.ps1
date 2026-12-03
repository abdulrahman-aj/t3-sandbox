# `t3-sandbox uninstall-windows`: undoes install.ps1. Destroys the sandbox
# first, so it logs out of Tailscale, then removes the distro and its disk,
# the scheduled tasks, the tray icon and the t3-sandbox command. WSL,
# Virtual Machine Platform and .wslconfig stay, since other WSL use may need
# them.
[CmdletBinding()]
param(
  # Don't ask first. For CI.
  [switch]$Yes,
  # Internal: this is the elevated copy, in a window of its own.
  [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 't3-sandbox'
$distro = 't3-sandbox'
$wsl = "$env:ProgramFiles\WSL\wsl.exe"
$env:WSL_UTF8 = '1'

if (-not $Yes) {
  $answer = Read-Host "Delete the sandbox, the $distro WSL distro and everything in it? [y/N]"
  if ($answer -notmatch '^[yY]') { exit 1 }
}
# The tasks need an administrator to remove.
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $argList = '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Yes', '-Elevated'
  exit (Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -PassThru).ExitCode
}
# Its window would close before anyone read it.
function Exit-Uninstall([int]$code) {
  if ($Elevated) { Read-Host 'Press Enter to close' | Out-Null }
  exit $code
}

$installed = Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
  Where-Object { $_.GetValue('DistributionName') -eq $distro }

if ($installed) {
  # destroy asks again; this answers it. A failed logout leaves the device in
  # the tailnet's admin console, and destroy says so.
  $ErrorActionPreference = 'Continue'
  'y' | & $wsl -d $distro -u agent --exec bash -lc 't3-sandbox destroy'
  if ($LASTEXITCODE -ne 0) { Write-Host "t3-sandbox destroy failed; nothing removed." -ForegroundColor Red; Exit-Uninstall 1 }
  & $wsl --unregister $distro
  if ($LASTEXITCODE -ne 0) { Write-Host "wsl --unregister $distro failed." -ForegroundColor Red; Exit-Uninstall 1 }
  $ErrorActionPreference = 'Stop'
}

foreach ($task in 't3-sandbox', 't3-sandbox-resume') {
  if (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $task
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
  }
}

Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 't3-sandbox-tray' -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.CommandLine -like "*$dir\tray.ps1*" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
$path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
$bin = Join-Path $dir 'bin'
if (($path -split ';') -contains $bin) {
  $key.SetValue('Path', (($path -split ';' | Where-Object { $_ -and $_ -ne $bin }) -join ';'), 'ExpandString')
}
Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue

Write-Host "Removed the sandbox, the $distro distro, its tasks, the tray icon and the t3-sandbox command."
Write-Host "Setup also set these in $env:USERPROFILE\.wslconfig, which apply to every distro:"
Write-Host '  [wsl2] memory, nestedVirtualization=true, vmIdleTimeout=-1'
Write-Host '  [general] instanceIdleTimeout=-1'
Write-Host 'Remove them if nothing else needs them.'
Exit-Uninstall 0
