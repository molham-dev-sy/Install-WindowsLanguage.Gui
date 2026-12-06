@echo off
rem Experimental GUI launcher (bilingual AR/EN).
rem The GUI hides this console window at once, asks for Administrator rights
rem itself, and runs the unchanged console installer.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-WindowsLanguage.Gui.ps1"
exit /b 0
