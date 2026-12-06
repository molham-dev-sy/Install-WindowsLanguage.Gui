@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"

rem =====================================================================
rem  Windows Language Installer - launcher
rem  The PowerShell script owns the version and performs the real work;
rem  this file only presents the front screen, elevates, reports the code.
rem  Keep this file ASCII-only: cmd.exe misparses multi-byte characters.
rem =====================================================================

set "APP_DIR=%~dp0"
if "%APP_DIR:~-1%"=="\" set "APP_DIR=%APP_DIR:~0,-1%"

rem The PowerShell script owns the version; this launcher only displays it.
set "APP_VERSION=unknown"
if exist "%~dp0Install-WindowsLanguage.ps1" (
    for /f "usebackq tokens=2 delims='" %%V in (`findstr /b /c:"$ScriptVersion" "%~dp0Install-WindowsLanguage.ps1"`) do set "APP_VERSION=%%V"
)

title Windows Language Installer %APP_VERSION%
color 0F

call :systeminfo
call :banner

rem ---------------------------------------------------------------- files
echo    [1/3]  Checking the installer files
if not exist "%~dp0Install-WindowsLanguage.ps1" (
    echo.
    echo    [X]  Install-WindowsLanguage.ps1 was not found.
    echo         Keep both files in the same folder, then run this launcher again.
    echo.
    pause
    exit /b 1
)
echo           OK
echo.

rem ------------------------------------------------------------ elevation
echo    [2/3]  Checking administrator rights
fltmc >nul 2>&1
if errorlevel 1 (
    echo           Not elevated - the UAC prompt must be approved
    echo.
    echo           A second window opens after you approve the prompt.
    echo           This window closes on its own; continue in that window.
    echo.
    rem Keep every argument so the elevated copy receives the same switches.
    set "LWI_ARGS=%*"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $a = $env:LWI_ARGS; if ([string]::IsNullOrWhiteSpace($a)) { Start-Process -FilePath '%~f0' -WorkingDirectory '%~dp0' -Verb RunAs -ErrorAction Stop } else { Start-Process -FilePath '%~f0' -WorkingDirectory '%~dp0' -Verb RunAs -ArgumentList $a -ErrorAction Stop } } catch { Write-Host '[X]  Administrator launch was cancelled or failed.' -ForegroundColor Red; exit 1 }"
    if errorlevel 1 (
        echo.
        echo    [X]  Administrator rights were not granted.
        echo         Windows features cannot be changed without them.
        echo         Run this launcher again and choose "Yes" in the UAC prompt.
        echo.
        pause
        exit /b 1
    )
    exit /b 0
)
echo           OK - running as administrator
echo.

rem ------------------------------------------------------------ hand over
echo    [3/3]  Starting the installer
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Unblock-File -LiteralPath '%~dp0Install-WindowsLanguage.ps1'" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-WindowsLanguage.ps1" %*
set "EXIT_CODE=%errorlevel%"

rem ---------------------------------------------------------------- result
echo.
echo    ----------------------------------------------------------------------
if "%EXIT_CODE%"=="0" (
    echo      RESULT   Completed successfully
    echo      LOGS     %APP_DIR%\Install-WindowsLanguage_Data\Logs
) else (
    echo      RESULT   Stopped with exit code %EXIT_CODE%
    echo      ACTION   Read the message above, then check the log folder:
    echo               %APP_DIR%\Install-WindowsLanguage_Data\Logs
)
echo    ----------------------------------------------------------------------
echo.

rem No pause here: the PowerShell script already waits for Enter when it is
rem interactive. A second pause kept the window open twice and hid the code.
exit /b %EXIT_CODE%

rem =====================================================================
rem  Front screen
rem =====================================================================
:systeminfo
set "OS_INFO=Windows  /  %PROCESSOR_ARCHITECTURE%"
for /f "tokens=1,2,*" %%A in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v ProductName 2^>nul ^| findstr /i "ProductName"') do set "OS_NAME=%%C"
for /f "tokens=1,2,*" %%A in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v DisplayVersion 2^>nul ^| findstr /i "DisplayVersion"') do set "OS_VER=%%C"
for /f "tokens=1,2,*" %%A in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuild 2^>nul ^| findstr /i "CurrentBuild"') do set "OS_BUILD=%%C"
for /f "tokens=1,2,*" %%A in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v UBR 2^>nul ^| findstr /i "UBR"') do set "OS_UBR=%%C"
rem UBR is stored as a hex DWORD (0x26f6); display it as a decimal revision.
if defined OS_UBR set /a OS_UBR=%OS_UBR% 2>nul
call :osname
if defined OS_NAME if defined OS_BUILD (
    set "OS_INFO=%OS_NAME% %OS_VER%  /  build %OS_BUILD%.%OS_UBR%  /  %PROCESSOR_ARCHITECTURE%"
)
exit /b 0

rem Windows 11 keeps the old "Windows 10" product name in the registry.
:osname
if not defined OS_BUILD exit /b 0
if %OS_BUILD% LSS 22000 exit /b 0
set "OS_NAME=%OS_NAME:Windows 10=Windows 11%"
exit /b 0

:banner
cls
echo.
echo    ======================================================================
echo        W I N D O W S   L A N G U A G E   I N S T A L L E R
echo    ======================================================================
echo        VERSION    %APP_VERSION%
echo        SYSTEM     %OS_INFO%
echo        LANGUAGES  ar-SA Arabic / en-US English / tr-TR Turkish / ru-RU Russian
echo        FOLDER     %APP_DIR%
echo    ----------------------------------------------------------------------
echo        Installs or removes Windows display languages together with
echo        their language features. Keep this window open until it ends.
echo    ======================================================================
echo.
exit /b 0
