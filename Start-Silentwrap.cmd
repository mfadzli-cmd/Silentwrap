@echo off
rem Opens the Silentwrap window. Double-click this file, or run it from a command prompt.
rem -ExecutionPolicy Bypass applies only to this one PowerShell process, so files
rem downloaded as a ZIP load without changing the computer's execution policy.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -Command "Import-Module -Name '%~dp0Silentwrap\Silentwrap.psd1'; Show-Silentwrap"
if errorlevel 1 pause
