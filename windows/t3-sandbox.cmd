@echo off
rem The t3-sandbox command on Windows: install.ps1 puts it on the PATH.
rem Everything but uninstall-windows runs the Linux command in the distro.
if /i "%~1"=="uninstall-windows" (
  rem One block: cmd parses it whole, so it finishes after uninstall.ps1
  rem deletes this file.
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\uninstall.ps1"
  exit /b
)
"%ProgramFiles%\WSL\wsl.exe" -d t3-sandbox --exec t3-sandbox %*
