@echo off
rem Opens the Silentwrap window without installing it. Double-click this file.
rem -ExecutionPolicy Bypass applies only to this one PowerShell process, so files
rem downloaded as a ZIP load without changing the computer's execution policy.
rem
rem No "Run as administrator" is needed, and none is asked for on purpose: the
rem installer is tested as administrator inside Windows Sandbox, a throwaway copy
rem of Windows, never on this PC. Windows asks for permission (UAC) only when
rem Silentwrap turns on Windows Sandbox, or tests on this machine.
echo Opening Silentwrap. Keep this window open while you use it.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Silentwrap\Gui\Start-Window.ps1"
if errorlevel 1 pause
