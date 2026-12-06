<#
.SYNOPSIS
    يبني نسخة EXE مستقلة من واجهة مثبّت لغات Windows.
    Builds a standalone EXE of the Windows language installer GUI.
.DESCRIPTION
    يضمّن Install-WindowsLanguage.Gui.ps1 و Install-WindowsLanguage.ps1 داخل مشغّل C#
    يُترجم بمترجم .NET Framework الموجود في Windows (csc.exe) بلا أي تنزيل.
    المخرج: Install-WindowsLanguage.Gui.exe في جذر المشروع.
#>
[CmdletBinding()]
param(
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'

$Root      = Split-Path -Parent $PSScriptRoot
$SourceDir = $PSScriptRoot
$GuiPath   = Join-Path $Root 'Install-WindowsLanguage.Gui.ps1'
$EnginePath= Join-Path $Root 'Install-WindowsLanguage.ps1'
$Launcher  = Join-Path $SourceDir 'Launcher.cs'

foreach ($required in @($GuiPath, $EnginePath, $Launcher)) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Missing file: $required" }
}

if (-not $OutputPath) { $OutputPath = Join-Path $Root 'Install-WindowsLanguage.Gui.exe' }

$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'csc.exe (.NET Framework 4) was not found on this system.' }

$arguments = @(
    '/nologo',
    '/target:winexe',
    '/platform:anycpu',
    '/optimize+',
    '/reference:System.dll',
    '/reference:System.Windows.Forms.dll',
    ('/win32icon:"{0}"' -f (Join-Path $SourceDir 'App.ico')),
    ('/out:"{0}"' -f $OutputPath),
    ('/resource:"{0}",gui.ps1' -f $GuiPath),
    ('/resource:"{0}",engine.ps1' -f $EnginePath),
    ('"{0}"' -f $Launcher)
)

Write-Host ('Compiling with {0}' -f $csc)
$output = & $csc @arguments 2>&1
$code   = $LASTEXITCODE
if ($output) { $output | ForEach-Object { Write-Host $_ } }
if ($code -ne 0) { throw "csc.exe failed with exit code $code" }
if (-not (Test-Path -LiteralPath $OutputPath)) { throw 'The compiler reported success but no EXE was produced.' }

$item = Get-Item -LiteralPath $OutputPath
Write-Host ('RESULT: OK  {0}  ({1:N0} bytes)' -f $item.FullName, $item.Length)
