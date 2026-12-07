<#
.SYNOPSIS
    Interactive, persistent installer for Windows display languages:
    Arabic (ar-SA), English (en-US), Turkish (tr-TR), Russian (ru-RU).

.DESCRIPTION
    1. MENU      - choose which languages to install and which one becomes the display language.
    2. DOWNLOAD  - files matching the EXACT Windows build are downloaded from Microsoft's servers
                   (build lookup via the UUP dump API, SHA1-verified). Nothing is installed yet.
    3. CONFIRM   - a summary of what was downloaded is shown; installation starts only after you type Y.
    4. INSTALL   - Language Pack + Features on Demand + LXP (Settings translation) from the
                   downloaded or local package files. Windows Update is opt-in only (-Source WindowsUpdate).
    5. SETTINGS  - display language, input list, formats, system locale, Welcome screen,
                   and the language-cleanup tasks are disabled so languages are not removed later.

    Interruption safety:
    - Every run writes a progress journal. If a run was closed or killed, the next run detects it,
      waits for any servicing operation still running, cleans interrupted downloads and temp files,
      removes half-installed language packages, restores services the old run changed,
      repairs the component store if needed, and then continues normally.
    - Only one copy of the script can run at a time.
    - Ctrl+C is ignored during installation, and long operations show progress every minute.

.PARAMETER Languages
    Skip the menu and install these languages. Example: -Languages ar-SA,tr-TR

.PARAMETER DisplayLanguage
    Skip the display-language menu. One of the supported languages, or Keep.

.PARAMETER Source
    Auto (default): local repository when -SourcePath is given, otherwise UUP dump.
    UUP: UUP dump only.  Local: -SourcePath only.
    WindowsUpdate: Windows Update only. It is the slowest option and is never used unless
    you ask for it explicitly.

.PARAMETER SourcePath
    Local provider: a folder or an .iso that holds the Language Pack and language-feature
    packages for the target build (for example the Microsoft "Languages and Optional
    Features" ISO, or a copy of it). Files are copied into the cache before installing.

.PARAMETER Yes
    Do not ask for confirmation before installing (fully unattended).

.PARAMETER DryRun
    Show which packages would be downloaded and installed, then stop.
    Nothing is downloaded, installed or changed (no service, policy or task edits).
    Runs without elevation; the installed-package inventory is then reported as unknown.

.PARAMETER UiLanguage
    Auto (default): Arabic headings and menus on Arabic Windows, English otherwise.
    en: English.  ar: Arabic.

.PARAMETER UninstallLanguages
    Remove installed language packs. Use with -Languages ar-SA,tr-TR or omit -Languages to select interactively.

.PARAMETER RepairSource
    Optional local matching repair source (folder or wim:/esd: image reference) for RestoreHealth.

.PARAMETER Components
    Optional language components to install, comma-separated: LanguagePack, BasicInput,
    Fonts, SettingsTranslation, Handwriting, OCR, Speech, TextToSpeech.
    Omit to install all components (the previous behaviour).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.ps1 -Languages ar-SA,ru-RU -DisplayLanguage ar-SA -Yes -Reboot

.EXAMPLE
    .\Install-WindowsLanguage.cmd -UninstallLanguages

.EXAMPLE
    .\Install-WindowsLanguage.cmd -DryRun
#>
[CmdletBinding()]
param(
    [string[]]$Languages = @(),
    [string]$DisplayLanguage = '',
    [ValidateSet('Auto', 'UUP', 'Local', 'WindowsUpdate')]
    [string]$Source = 'Auto',
    [string]$SourcePath = '',
    [switch]$Yes,
    [ValidateSet('Auto', 'en', 'ar')]
    [string]$UiLanguage = 'Auto',
    [switch]$DryRun,
    [switch]$SkipSystemLocale,
    [switch]$RepairComponentStore,
    [string]$RepairSource = '',
    [switch]$LeaveServicesEnabled,
    [switch]$CleanCache,
    [switch]$Reboot,
    [string[]]$Components = @(),
    [switch]$Resume,
    [switch]$UninstallLanguages
)

# =====================================================================
#  Never close silently: any unexpected error is shown and the window waits
# =====================================================================
trap {
    try { [Console]::TreatControlCAsInput = $false } catch { }
    Write-Host ''
    Write-Host "[FATAL] $($_.Exception.Message)" -ForegroundColor Red
    if ($_.InvocationInfo) {
        Write-Host "        line $($_.InvocationInfo.ScriptLineNumber): $("$($_.InvocationInfo.Line)".Trim())" -ForegroundColor Gray
    }
    Write-Host '        Run the script again: it will detect this stop and recover automatically.' -ForegroundColor Yellow
    if ($script:StateDirty -and $script:OriginalSystemState -and -not $LeaveServicesEnabled) {
        try { Restore-SystemState $script:OriginalSystemState -SkipServices:$LeaveServicesEnabled } catch { Write-Host "        System-state restore warning: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    try { Stop-Transcript | Out-Null } catch { }
    Exit-SingleInstance
    if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) { Read-Host "`nPress Enter to exit" | Out-Null }
    exit 1
}

# =====================================================================
#  Environment checks (must run before any .NET call)
# =====================================================================
$langMode = "$($ExecutionContext.SessionState.LanguageMode)"
if ($langMode -ne 'FullLanguage') {
    Write-Host ''
    Write-Host "[X] PowerShell is running in '$langMode' mode, so this script cannot run." -ForegroundColor Red
    Write-Host '    This is enforced by Windows security (Smart App Control, WDAC/Device Guard or AppLocker).' -ForegroundColor Yellow
    Write-Host '    Try: right-click the .ps1 > Properties > tick "Unblock" > OK, then run it again.' -ForegroundColor Yellow
    Write-Host '    If Smart App Control is On (Windows Security > App & browser control), it blocks unsigned scripts.' -ForegroundColor Yellow
    Read-Host "`nPress Enter to exit" | Out-Null
    exit 1
}

# Remove the "downloaded from the internet" mark so Windows does not block the elevated copy
Unblock-File -LiteralPath $PSCommandPath -ErrorAction SilentlyContinue

# =====================================================================
#  Self-elevate and force Windows PowerShell 5.1
# =====================================================================
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

if ((-not $isAdmin -and -not $DryRun) -or $PSVersionTable.PSEdition -eq 'Core') {
    $paramArgs = @()
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) {
            if ($kv.Value.IsPresent) { $paramArgs += "-$($kv.Key)" }
        } elseif ($kv.Value -is [array]) {
            $paramArgs += "-$($kv.Key)"; $paramArgs += ($kv.Value -join ',')
        } else {
            $paramArgs += "-$($kv.Key)"; $paramArgs += "$($kv.Value)"
        }
    }
    if ($isAdmin) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @paramArgs
        exit $LASTEXITCODE
    }
    $argLine = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"") + $paramArgs
    try {
        Start-Process -FilePath powershell.exe -Verb RunAs -ArgumentList $argLine -ErrorAction Stop
    } catch {
        Write-Host "[X] Could not start as Administrator: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host '    Accept the UAC prompt, or right-click PowerShell > Run as administrator and run the script from there.' -ForegroundColor Yellow
        Read-Host "`nPress Enter to exit" | Out-Null
    }
    exit
}

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# =====================================================================
#  Configuration
# =====================================================================
# Versioning: bump PATCH for fixes and MINOR for backward-compatible features.
$ScriptVersion = '1.5.0'

$Supported = [ordered]@{
    'ar-SA' = 'Arabic'
    'en-US' = 'English (United States)'
    'tr-TR' = 'Turkish'
    'ru-RU' = 'Russian'
}
$SupportedKeys = @($Supported.Keys)

# Supplemental font Features on Demand per language (Latin/Cyrillic are built in)
$FontScripts = @{ 'ar-SA' = 'Arab' }

# Selectable components. The display pack is the base and is always installed;
# everything else can be skipped to shorten the download and servicing time.
$AllComponents = @('LanguagePack','BasicInput','Fonts','SettingsTranslation','Handwriting','OCR','Speech','TextToSpeech')
$script:SelectedComponents = @($Components | ForEach-Object { $_ -split ',' } |
    ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
if ($script:SelectedComponents.Count -eq 0) { $script:SelectedComponents = @($AllComponents) }
if ($script:SelectedComponents -notcontains 'LanguagePack') {
    $script:SelectedComponents = @('LanguagePack') + $script:SelectedComponents
}

function Test-Component([string]$Name) {
    return ($script:SelectedComponents -contains $Name)
}

function Get-CapabilityComponent([string]$Name) {
    if ($Name -like 'Language.Fonts.*')       { return 'Fonts' }
    if ($Name -like 'Language.Basic~*')        { return 'BasicInput' }
    if ($Name -like 'Language.Handwriting~*')  { return 'Handwriting' }
    if ($Name -like 'Language.OCR~*')          { return 'OCR' }
    if ($Name -like 'Language.Speech~*')       { return 'Speech' }
    if ($Name -like 'Language.TextToSpeech~*') { return 'TextToSpeech' }
    return 'LanguagePack'
}

function Get-PackageComponent([string]$Name) {
    if ($Name -match '(?i)Client-Language-?Pack')          { return 'LanguagePack' }
    if ($Name -match '(?i)LanguageFeatures-Basic-')        { return 'BasicInput' }
    if ($Name -match '(?i)LanguageFeatures-Handwriting-')  { return 'Handwriting' }
    if ($Name -match '(?i)LanguageFeatures-OCR-')          { return 'OCR' }
    if ($Name -match '(?i)LanguageFeatures-Speech-')       { return 'Speech' }
    if ($Name -match '(?i)LanguageFeatures-TextToSpeech-') { return 'TextToSpeech' }
    if ($Name -match '(?i)LanguageFeatures-Fonts-')        { return 'Fonts' }
    if ($Name -match '(?i)LanguageExperiencePack')         { return 'SettingsTranslation' }
    return 'LanguagePack'
}

function Test-ComponentSelectedForCapability([string]$Name) {
    return (Test-Component (Get-CapabilityComponent $Name))
}

function Test-ComponentSelectedForPackage([string]$Name) {
    return (Test-Component (Get-PackageComponent $Name))
}

$UupApi         = 'https://api.uupdump.net'
$MaxCandidates  = 6
$ScriptDirectory = Split-Path -Parent $PSCommandPath
$scriptFolderName = Split-Path -Leaf $ScriptDirectory
if ($scriptFolderName -eq 'State' -and (Split-Path -Leaf (Split-Path -Parent $ScriptDirectory)) -eq 'Install-WindowsLanguage_Data') {
    $DataRoot = Split-Path -Parent $ScriptDirectory
} else {
    $DataRoot = Join-Path $ScriptDirectory 'Install-WindowsLanguage_Data'
}
$StateRoot      = Join-Path $DataRoot 'State'
$StateFile      = Join-Path $StateRoot 'state.json'
$LegacyStateRoot = Join-Path $env:ProgramData 'LangPackCache'
$LegacyStateFile = Join-Path $LegacyStateRoot 'state.json'
$CacheParent    = Join-Path $DataRoot 'Packages'
$TempRoot       = Join-Path $DataRoot 'Temp'
$LogRoot        = Join-Path $DataRoot 'Logs'
$ResumeTaskName = 'LanguageInstallerResume'

$interactiveLang    = -not $PSBoundParameters.ContainsKey('Languages') -and -not $UninstallLanguages
$interactiveDisplay = -not $PSBoundParameters.ContainsKey('DisplayLanguage') -and $interactiveLang

$script:changedServices     = @()
$script:PendingFromPrevious = $false
$script:AutoRepair          = $false
$script:RunStarted          = (Get-Date).ToString('s')
$script:OriginalSystemState = $null
$script:StateDirty          = $false
$script:ChangedTasks        = @()
$script:InstanceMutex       = $null
$script:InventoryUnavailable = $false

# Named mutex: a second copy stops immediately even if the journal was deleted.
function Enter-SingleInstance {
    foreach ($scope in @('Global', 'Local')) {
        try {
            $mutex = New-Object System.Threading.Mutex($false, "$scope\Install-WindowsLanguage")
            $acquired = $false
            try { $acquired = $mutex.WaitOne(0) }
            catch [System.Threading.AbandonedMutexException] { $acquired = $true }
            if (-not $acquired) { $mutex.Dispose(); return $false }
            $script:InstanceMutex = $mutex
            return $true
        } catch { }
    }
    return $true
}

function Exit-SingleInstance {
    if ($script:InstanceMutex) {
        try { $script:InstanceMutex.ReleaseMutex() } catch { }
        try { $script:InstanceMutex.Dispose() } catch { }
        $script:InstanceMutex = $null
    }
}

# =====================================================================
#  Output helpers and bilingual interface
# =====================================================================
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:UiCulture = if ($UiLanguage -eq 'Auto') {
    if ((Get-Culture).TwoLetterISOLanguageName -eq 'ar') { 'ar' } else { 'en' }
} else { $UiLanguage }

$script:Strings = @{
    en = @{
        ChoicePrompt      = '  Your choice'
        InvalidChoice     = 'Invalid choice, try again.'
        OperationTitle    = '  Choose an operation:'
        OperationInstall  = '    1) Install or repair language packages'
        OperationRemove   = '    2) Remove installed language packages'
        OperationQuit     = '    Q) Quit'
        LanguageTitle     = '  Select the languages to install:'
        LanguageHint      = '  Your choice (e.g. 1,3)'
        AllLanguages      = '    A) All languages'
        RemovalTitle      = '  Select installed language packages to remove:'
        RemovalHint       = '  Your choice (e.g. 1,2)'
        Cancel            = '    Q) Cancel'
        NoRemovable       = 'No removable language packages were found.'
        DisplayTitle      = '  Select the Windows display language:'
        KeepCurrent       = '    0) Keep the current display language'
        DisplayHint       = '  Your choice (Enter = 0)'
        ConfirmRemove     = '  Permanently remove these language packages'
        ConfirmCache      = '  Also delete the downloaded installer files for these languages'
        ConfirmInstall    = '  Start installation now?'
        ConfirmNearby     = '  Use this nearby build? Package compatibility is not guaranteed'
        ConfirmRestartNow = '  Restart now and continue automatically after sign-in (no re-download)?'
        ConfirmRepair     = '  Run RestoreHealth now? It can take 10-30 minutes; answer N to continue without repair'
        ConfirmResume     = '  Continue automatically after restart (no re-download)?'
        ConfirmReboot     = '  Reboot now?'
        NextSteps         = '    Next steps:'
        NextReboot        = '      - Reboot (or at least sign out and back in): the display language applies only at sign-in.'
        NextResume        = '      - After signing in, the script continues by itself and installs the missing parts.'
        NextUpdate        = '      - Install the latest Cumulative Update so every translated file is refreshed.'
        DryRunBanner      = 'DRY RUN: nothing was downloaded, installed or changed.'
    }
    ar = @{
        ChoicePrompt      = '  اختيارك'
        InvalidChoice     = 'اختيار غير صالح، حاول مرة أخرى.'
        OperationTitle    = '  اختر العملية:'
        OperationInstall  = '    1) تثبيت أو إصلاح حزم اللغات'
        OperationRemove   = '    2) إزالة حزم اللغات المثبّتة'
        OperationQuit     = '    Q) خروج'
        LanguageTitle     = '  اختر اللغات المراد تثبيتها:'
        LanguageHint      = '  اختيارك (مثال: 1,3)'
        AllLanguages      = '    A) كل اللغات'
        RemovalTitle      = '  اختر حزم اللغات المثبّتة لإزالتها:'
        RemovalHint       = '  اختيارك (مثال: 1,2)'
        Cancel            = '    Q) إلغاء'
        NoRemovable       = 'لم يتم العثور على حزم لغات قابلة للإزالة.'
        DisplayTitle      = '  اختر لغة عرض ويندوز:'
        KeepCurrent       = '    0) الإبقاء على لغة العرض الحالية'
        DisplayHint       = '  اختيارك (Enter = 0)'
        ConfirmRemove     = '  إزالة حزم اللغات هذه نهائيًا'
        ConfirmCache      = '  هل تريد أيضًا حذف ملفات التثبيت التي تم تنزيلها لهذه اللغات'
        ConfirmInstall    = '  بدء التثبيت الآن؟'
        ConfirmNearby     = '  هل تريد استخدام هذا البناء القريب؟ توافق الحزمة غير مضمون'
        ConfirmRestartNow = '  هل تريد إعادة التشغيل الآن والمتابعة تلقائيًا بعد تسجيل الدخول (بدون إعادة تنزيل)؟'
        ConfirmRepair     = '  هل تريد تشغيل RestoreHealth الآن؟ قد يستغرق 10-30 دقيقة؛ اختر N للمتابعة بدون إصلاح'
        ConfirmResume     = '  هل تريد المتابعة تلقائيًا بعد إعادة التشغيل (بدون إعادة تنزيل)؟'
        ConfirmReboot     = '  إعادة التشغيل الآن؟'
        NextSteps         = '    الخطوات التالية:'
        NextReboot        = '      - أعد التشغيل (أو على الأقل سجّل الخروج ثم الدخول): لغة العرض تُطبَّق عند تسجيل الدخول فقط.'
        NextResume        = '      - بعد تسجيل الدخول سيُكمل السكربت تلقائيًا ويثبّت الأجزاء الناقصة.'
        NextUpdate        = '      - ثبّت أحدث تحديث تراكمي حتى يتم تحديث جميع الملفات المترجمة.'
        DryRunBanner      = 'وضع المعاينة: لم يتم تنزيل أو تثبيت أو تغيير أي شيء.'
    }
}

function T([string]$Key, [object[]]$Values) {
    $text = $script:Strings[$script:UiCulture][$Key]
    if (-not $text) { $text = $script:Strings['en'][$Key] }
    if (-not $text) { return $Key }
    if ($Values -and $Values.Count -gt 0) { return ($text -f $Values) }
    return $text
}

$script:StepTranslations = @{
    'Preparing services'                                                      = 'تهيئة الخدمات'
    'Phase 1: downloading packages for this exact build'                      = 'المرحلة 1: تنزيل الحزم المطابقة لهذا البناء'
    'Ready to install'                                                        = 'جاهز للتثبيت'
    'Removing policies that block or auto-remove languages'                   = 'إزالة السياسات التي تمنع اللغات أو تحذفها تلقائيًا'
    'Checking component store'                                                = 'فحص مخزن المكوّنات'
    'Starting installation services'                                          = 'تشغيل خدمات التثبيت'
    'Phase 2: installing'                                                     = 'المرحلة 2: التثبيت'
    'Applying language settings'                                              = 'تطبيق إعدادات اللغة'
    'Preventing automatic language removal'                                   = 'منع الإزالة التلقائية للغات'
    'Summary'                                                                 = 'الملخّص'
    'Recovering from an interrupted run'                                      = 'استعادة بعد تشغيل متوقف'
    'Pending restart detected'                                                = 'تم اكتشاف إعادة تشغيل معلّقة'
    'Restoring original services, policies, and scheduled-task states'        = 'استعادة الخدمات والسياسات وحالات المهام الأصلية'
    'Restoring original service states (language policies and tasks are kept)' = 'استعادة حالات الخدمات الأصلية (مع الإبقاء على سياسات ومهام حماية اللغة)'
}

function Step($m) {
    Write-Host "`n==> $m" -ForegroundColor Cyan
    if ($script:UiCulture -eq 'ar') {
        $translated = $script:StepTranslations[$m]
        if ($translated) { Write-Host "    $translated" -ForegroundColor DarkCyan }
    }
}
function Ok($m)   { Write-Host "    [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "    [!]  $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "    [X]  $m" -ForegroundColor Red }

function New-OperationLogPath([string]$Label) {
    $safeLabel = [regex]::Replace($Label, '[^A-Za-z0-9_.-]', '_')
    return (Join-Path $LogRoot ("{0}_{1}_{2}.log" -f $safeLabel, (Get-Date -Format 'yyyyMMdd_HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0,8))))
}

function New-Heartbeat { return [pscustomobject]@{ Sw = [Diagnostics.Stopwatch]::StartNew(); Next = 60 } }
function Step-Heartbeat($Hb, [string]$Label) {
    if ($Hb.Sw.Elapsed.TotalSeconds -ge $Hb.Next) {
        Write-Host ("      ... {0}: still working ({1:hh\:mm\:ss}) - please do not close this window" -f $Label, $Hb.Sw.Elapsed) -ForegroundColor Gray
        $Hb.Next += 60
    }
}

function Set-CtrlCBlocked([bool]$On) { try { [Console]::TreatControlCAsInput = $On } catch { } }

try { $Host.UI.RawUI.ForegroundColor = 'White' } catch { }

function Resolve-Lang([string]$Tag) {
    return ($SupportedKeys | Where-Object { $_ -eq $Tag.Trim() } | Select-Object -First 1)
}

function Read-YesNo([string]$Prompt) {
    while ($true) {
        $a = Read-Host "$Prompt (Y/N)"
        if ($a -match '^\s*[Yy]') { return $true }
        if ($a -match '^\s*[Nn]') { return $false }
    }
}

function Wait-Exit {
    if ($interactiveLang -or -not $Yes -or $Resume) { Read-Host "`nPress Enter to exit" | Out-Null }
}

# =====================================================================
#  Progress journal (interruption detection)
# =====================================================================
function Save-State([string]$Phase) {
    if ($DryRun) { return }
    try {
        New-Item -Path $StateRoot -ItemType Directory -Force | Out-Null
        [pscustomobject]@{
            Pid             = $PID
            ProcessStartedUtc = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
            ScriptPath      = $PSCommandPath
            Started         = $script:RunStarted
            Updated         = (Get-Date).ToString('s')
            Phase           = $Phase
            Languages       = @($Languages)
            ChangedServices = @($script:changedServices)
            ChangedTasks    = @($script:ChangedTasks)
            OriginalState   = $script:OriginalSystemState
        } | ConvertTo-Json -Depth 8 | Set-Content -Path $StateFile -Encoding UTF8
    } catch { }
}

function Clear-State { if ($DryRun) { return }; Remove-Item -Path $StateFile -Force -ErrorAction SilentlyContinue }

function Get-PreviousState {
    $source = if (Test-Path $StateFile) { $StateFile } elseif (Test-Path $LegacyStateFile) { $LegacyStateFile } else { return $null }
    try {
        $state = Get-Content -Path $source -Raw | ConvertFrom-Json
        if ($source -eq $LegacyStateFile) {
            if (-not $DryRun) {
                Copy-Item -LiteralPath $LegacyStateFile -Destination $StateFile -Force -ErrorAction Stop
                # The old journal has now been adopted. Leaving it in place made every later
                # run replay a week-old "interrupted run" and redo the recovery work.
                Remove-Item -LiteralPath $LegacyStateFile -Force -ErrorAction SilentlyContinue
            }
            Warn "Recovered the previous run journal from its old location: $LegacyStateFile"
        }
        return $state
    } catch { Warn "Could not read the previous run journal: $($_.Exception.Message)"; return $null }
}

function Get-RegistrySnapshot([string]$Path, [string[]]$Names) {
    $keyExists = Test-Path -LiteralPath $Path
    $values = @{}
    foreach ($name in $Names) {
        $exists = $false; $value = $null; $kind = $null
        if ($keyExists) {
            try {
                $key = Get-Item -LiteralPath $Path -ErrorAction Stop
                $exists = $key.GetValueNames() -contains $name
                if ($exists) { $value = $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames'); $kind = $key.GetValueKind($name).ToString() }
            } catch { }
        }
        $values[$name] = [pscustomobject]@{ Exists = $exists; Value = $value; Kind = $kind }
    }
    return [pscustomobject]@{ Path = $Path; KeyExists = $keyExists; Values = $values }
}

function Restore-RegistrySnapshot($Snapshot) {
    if (-not $Snapshot) { return }
    $names = if ($Snapshot.Values -is [System.Collections.IDictionary]) { @($Snapshot.Values.Keys) } else { @($Snapshot.Values.PSObject.Properties | ForEach-Object Name) }
    foreach ($name in $names) {
        $item = if ($Snapshot.Values -is [System.Collections.IDictionary]) { $Snapshot.Values[$name] } else { $Snapshot.Values.$name }
        if ($item.Exists) {
            if (-not (Test-Path -LiteralPath $Snapshot.Path)) { New-Item -Path $Snapshot.Path -Force | Out-Null }
            Set-ItemProperty -LiteralPath $Snapshot.Path -Name $name -Value $item.Value -Type $item.Kind -ErrorAction Stop
        } else {
            Remove-ItemProperty -LiteralPath $Snapshot.Path -Name $name -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $Snapshot.KeyExists -and (Test-Path -LiteralPath $Snapshot.Path)) {
        $key = Get-Item -LiteralPath $Snapshot.Path -ErrorAction SilentlyContinue
        if ($key -and $key.GetValueNames().Count -eq 0 -and $key.GetSubKeyNames().Count -eq 0) {
            Remove-Item -LiteralPath $Snapshot.Path -Force -ErrorAction SilentlyContinue
        }
    }
}

function Capture-SystemState {
    $serviceState = @{}
    foreach ($name in @('TrustedInstaller', 'BITS', 'wuauserv', 'UsoSvc')) {
        $svc = Get-CimInstance Win32_Service -Filter "Name='$name'" -ErrorAction SilentlyContinue
        if ($svc) { $serviceState[$name] = [pscustomobject]@{ StartMode = $svc.StartMode; State = $svc.State } }
        else {
            $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
            if ($svc) {
                $mode = switch ("$($svc.StartType)") { 'Automatic' {'Auto'} 'Manual' {'Manual'} 'Disabled' {'Disabled'} default {'Unknown'} }
                $serviceState[$name] = [pscustomobject]@{ StartMode = $mode; State = "$($svc.Status)" }
            }
        }
    }
    $taskState = @()
    foreach ($task in @(@{ Path = '\Microsoft\Windows\MUI\'; Name = 'LPRemove' }, @{ Path = '\Microsoft\Windows\LanguageComponentsInstaller\'; Name = 'Uninstallation' })) {
        $t = Get-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction SilentlyContinue
        if ($t) { $taskState += [pscustomobject]@{ Path = $task.Path; Name = $task.Name; Enabled = [bool]$t.Settings.Enabled } }
    }
    return [pscustomobject]@{
        Services = $serviceState; Tasks = $taskState
        Policies = @(
            (Get-RegistrySnapshot 'HKLM:\SOFTWARE\Policies\Microsoft\Control Panel\International' @('RestrictLanguagePacksAndFeatures','BlockCleanupOfUnusedPreinstalledLangPacks')),
            (Get-RegistrySnapshot 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Servicing' @('RepairContentServerSource'))
        )
    }
}

function Restore-SystemState($Snapshot, [switch]$SkipServices, [switch]$PreserveLanguageProtection) {
    if (-not $Snapshot) { return }
    if (-not $isAdmin) {
        Warn 'Not elevated: system state was not modified, so nothing needs to be restored.'
        return
    }
    foreach ($policy in @($Snapshot.Policies)) {
        if ($PreserveLanguageProtection -and $policy.Path -eq 'HKLM:\SOFTWARE\Policies\Microsoft\Control Panel\International') { continue }
        try { Restore-RegistrySnapshot $policy } catch { Warn "Could not restore policy registry values: $($_.Exception.Message)" }
    }
    if (-not $PreserveLanguageProtection) {
        foreach ($task in @($Snapshot.Tasks)) {
            try {
                if ($task.Enabled) { Enable-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction Stop | Out-Null }
                else { Disable-ScheduledTask -TaskPath $task.Path -TaskName $task.Name -ErrorAction Stop | Out-Null }
            } catch { Warn "Could not restore scheduled task $($task.Name): $($_.Exception.Message)" }
        }
    }
    if ($SkipServices) { return }
    $serviceNames = if ($Snapshot.Services -is [System.Collections.IDictionary]) { @($Snapshot.Services.Keys) } else { @($Snapshot.Services.PSObject.Properties | ForEach-Object Name) }
    foreach ($name in $serviceNames) {
        $service = if ($Snapshot.Services -is [System.Collections.IDictionary]) { $Snapshot.Services[$name] } else { $Snapshot.Services.$name }
        # Looked up outside the try block: continue inside a try is fragile in PowerShell 5.1.
        $current = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $current) { continue }
        try {
            $mode = $service.StartMode
            $start = switch ($mode) { { $_ -in 'Auto','Automatic' } {'auto'} 'Manual' {'demand'} 'Disabled' {'disabled'} default {$null} }
            if ($start) { & sc.exe config $name start= $start | Out-Null }
            if ($service.State -eq 'Running' -and $current.Status -ne 'Running') {
                # sc.exe start hands the request to the SCM and returns at once; Start-Service
                # waits for the service to report Running, which on BITS took minutes.
                & sc.exe start $name | Out-Null
                for ($i = 0; $i -lt 20; $i++) {
                    Start-Sleep -Seconds 1
                    try { $current.Refresh() } catch { }
                    if ($current.Status -eq 'Running') { break }
                }
                if ($current.Status -ne 'Running') { Warn "Service ${name} did not start within 20 seconds; it was left as it is." }
            } elseif ($service.State -eq 'Stopped' -and $current.Status -ne 'Stopped') {
                Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
            }
        } catch { Warn "Could not restore service ${name}: $($_.Exception.Message)" }
    }
}

# =====================================================================
#  DISM / servicing helpers
# =====================================================================
function Get-ErrorHint([string]$hex) {
    switch ($hex) {
        '800F081E' { 'Package not applicable: build, architecture or edition mismatch.' }
        '800F081F' { 'Source files not found.' }
        '800F0954' { 'Blocked by WSUS/Group Policy.' }
        '800F0922' { 'Servicing failure: component store/servicing stack damaged, or an interrupted install. Restart and run again.' }
        '800F0988' { 'Component store problem. Try -RepairComponentStore.' }
        '800F0831' { 'Component store is missing files from an earlier update. Install the latest Cumulative Update, then run again.' }
        '800F082F' { 'A restart is pending. Restart and run the script again.' }
        '80070BC9' { 'A restart is required to finish an earlier operation. Restart and run the script again.' }
        '80070020' { 'Files are in use by another servicing operation. Wait a few minutes or restart.' }
        '800706BE' { 'Servicing process crashed (often after an interrupted install). Restart and run again.' }
        '80070005' { 'Access denied: Windows Update service locked/disabled, or security software blocking servicing.' }
        '00000005' { 'Access denied: Windows Update service locked/disabled, or a restart is pending.' }
        '8024402C' { 'Cannot reach Windows Update (network/proxy/DNS).' }
        '80240438' { 'Cannot reach Windows Update (network or update policy).' }
        default    { "See $env:windir\Logs\DISM\dism.log" }
    }
}

function Show-DismDetail($Output) {
    $inError = $false; $shown = 0
    foreach ($l in @($Output | ForEach-Object { "$_".Trim() } | Where-Object { $_ })) {
        if ($l -match '^Error') { $inError = $true }
        if ($inError -and $shown -lt 4) { Write-Host "         $l" -ForegroundColor Yellow; $shown++ }
    }
    $log = "$env:windir\Logs\DISM\dism.log"
    if (Test-Path $log) {
        Get-Content $log -Tail 300 -ErrorAction SilentlyContinue |
            Select-String -Pattern ', Error ' | Select-Object -Last 3 |
            ForEach-Object { Write-Host "         log: $($_.Line.Trim())" -ForegroundColor Gray }
    }
}

function Invoke-Dism {
    param([string[]]$Arguments, [switch]$Quiet)
    New-Item -Path $TempRoot -ItemType Directory -Force | Out-Null
    $outFile = Join-Path $TempRoot ('dism_' + [guid]::NewGuid().ToString('N') + '.txt')
    $dismLog = New-OperationLogPath 'DISM'
    $argStr  = (@('/English', '/NoRestart', "/LogPath:$dismLog") + $Arguments | ForEach-Object {
                    if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $p = Start-Process -FilePath 'dism.exe' -ArgumentList $argStr -NoNewWindow -PassThru -RedirectStandardOutput $outFile
    $null = $p.Handle
    $hb = New-Heartbeat
    while (-not $p.WaitForExit(1000)) {
        Step-Heartbeat $hb 'DISM servicing'
        Write-Progress -Activity 'Windows servicing (DISM)' -Status 'Processing package; this phase may take several minutes' -PercentComplete -1
    }
    Write-Progress -Activity 'Windows servicing (DISM)' -Completed
    $p.WaitForExit()
    $code = $p.ExitCode
    $out  = @(Get-Content -Path $outFile -ErrorAction SilentlyContinue)
    Remove-Item -Path $outFile -Force -ErrorAction SilentlyContinue

    $ok = ($code -eq 0 -or $code -eq 3010)
    if (-not $ok -and -not $Quiet) {
        $hex = '{0:X8}' -f $code
        Fail "DISM failed: 0x$hex - $(Get-ErrorHint $hex)"
        Show-DismDetail $out
    }
    return @{ Ok = $ok; Code = $code; Output = $out }
}

function Invoke-LongCmd {
    # Runs a long cmdlet in a background job so progress can be shown while it works
    param([scriptblock]$Block, [object[]]$ArgList = @(), [string]$Label = 'Working')
    $job = $null
    try { $job = Start-Job -ScriptBlock $Block -ArgumentList $ArgList -ErrorAction Stop }
    catch { & $Block @ArgList; return }
    $hb = New-Heartbeat
    try {
        while ($job.State -in 'NotStarted', 'Running') {
            $null = Wait-Job -Job $job -Timeout 5
            Step-Heartbeat $hb $Label
        }
        Receive-Job -Job $job -ErrorAction Stop | Out-Null
        if ($job.State -eq 'Failed') {
            $reason = $job.ChildJobs[0].JobStateInfo.Reason
            if ($reason) { throw $reason } else { throw "$Label failed." }
        }
    } finally {
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
}

function Test-RebootPending {
    return (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
           (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending')
}

function Wait-ServicingIdle([int]$Minutes = 3) {
    $deadline = (Get-Date).AddMinutes($Minutes)
    $hb = New-Heartbeat
    while ((Get-Process TiWorker -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        Step-Heartbeat $hb 'Waiting for Windows servicing to settle'
    }
}

# =====================================================================
#  Installed state
# =====================================================================
$script:PackageCache = $null
function Update-PackageCache {
    try {
        $script:PackageCache = @(Get-WindowsPackage -Online -LogPath (New-OperationLogPath 'PackageInventory') -ErrorAction Stop |
            Where-Object { $_.PackageName -like '*LanguagePack*' -and $_.PackageState -eq 'Installed' })
    } catch {
        # DISM raises a terminating error without elevation; never let that become fatal.
        $script:PackageCache = @()
        if (-not $script:InventoryUnavailable) {
            $script:InventoryUnavailable = $true
            Warn "Installed package state is unavailable: $($_.Exception.Message)"
        }
    }
}

function Test-LanguagePack([string]$Lang) {
    if ($null -eq $script:PackageCache) { Update-PackageCache }
    return [bool]($script:PackageCache | Where-Object { $_.PackageName -like "*Client-LanguagePack-Package*~$Lang~*" })
}

$script:CapCache = $null
function Update-CapCache {
    try {
        $script:CapCache = @(Get-WindowsCapability -Online -LogPath (New-OperationLogPath 'CapabilityInventory') -ErrorAction Stop | Where-Object { $_.Name -like 'Language.*' })
    } catch {
        $script:CapCache = @()
        if (-not $script:InventoryUnavailable) {
            $script:InventoryUnavailable = $true
            Warn "Installed capability state is unavailable: $($_.Exception.Message)"
        }
    }
}

function Get-MissingCapabilities([string]$Lang, [switch]$RequiredOnly) {
    if ($null -eq $script:CapCache) { Update-CapCache }
    return @($script:CapCache | Where-Object {
        $_.State -ne 'Installed' -and
        (Test-ComponentSelectedForCapability $_.Name) -and
        -not ($RequiredOnly -and $_.Name -like 'Language.Fonts.*') -and (
            $_.Name -like "Language.*~~~$Lang~*" -or
            ($FontScripts[$Lang] -and $_.Name -like "Language.Fonts.$($FontScripts[$Lang])~*"))
    })
}

function Test-CapabilityInstalled([string]$Name) {
    # Answer from the existing inventory first; run a full DISM inventory only on a miss.
    if ($null -eq $script:CapCache) { Update-CapCache }
    $hit = @($script:CapCache | Where-Object { $_.Name -eq $Name -and $_.State -in 'Installed','InstallPending' })
    if ($hit.Count -gt 0) { return $true }
    Update-CapCache
    return [bool]($script:CapCache | Where-Object { $_.Name -eq $Name -and $_.State -in 'Installed','InstallPending' })
}

function Test-OfflineFeaturePackage([string]$Path, [string]$Lang) {
    try {
        $details = Get-WindowsPackage -Online -PackagePath $Path -LogPath (New-OperationLogPath 'PackageInfo') -ErrorAction Stop
        $identity = "$($details.PackageName)"
        if (-not $identity) { throw 'DISM returned no package identity.' }
        $languageMatch = $identity -match "(?i)LanguageFeatures-.*-$([regex]::Escape($Lang))-Package"
        $fontMatch = $FontScripts[$Lang] -and $identity -match "(?i)LanguageFeatures-Fonts-$([regex]::Escape($FontScripts[$Lang]))-Package"
        if (-not ($languageMatch -or $fontMatch)) {
            Warn "Offline feature package language identity does not match ${Lang}: $([IO.Path]::GetFileName($Path))"
            return $false
        }
        if ($identity -match '~(amd64|arm64|x86)~' -and $Matches[1] -ne $Arch) {
            Warn "Offline feature package architecture does not match ${Arch}: $([IO.Path]::GetFileName($Path))"
            return $false
        }
        if ($identity -notmatch '~\d+\.\d+\.(\d+)\.\d+$') {
            Warn "Could not verify the offline feature package build: $([IO.Path]::GetFileName($Path))"
            return $false
        }
        $packageBuild = [int]$Matches[1]
        # Windows 11 26H2 reports build 26300, but its language feature packages stay on the
        # 26100 servicing branch, so a package built for 26100 is the matching one here.
        # Refusing it sent every feature to Windows Update, where each attempt burned
        # 5-16 minutes and then failed with 0x800F081F (source files not found).
        # Only a package from a NEWER build than this Windows is really unusable.
        if ($packageBuild -gt $BuildMajor) {
            Warn "Skipping offline feature package built for $packageBuild on Windows build $BuildMajor (newer than this Windows); Windows Update will provide the matching capability."
            return $false
        }
        if ($packageBuild -ne $BuildMajor) {
            Write-Host "    Using the offline feature package built for $packageBuild (this Windows services the $packageBuild package branch)." -ForegroundColor Gray
        }
        return $true
    } catch {
        Warn "Could not validate offline feature package $([IO.Path]::GetFileName($Path)): $($_.Exception.Message)"
        return $false
    }
}

function Test-LXP([string]$Lang) {
    # en-US UI is built into Windows and needs no LXP
    if ($Lang -eq 'en-US') { return $true }
    return [bool](Get-AppxPackage -Name "Microsoft.LanguageExperiencePack$Lang" -ErrorAction SilentlyContinue)
}

function Get-LangStatus([string]$Lang) {
    if (-not (Test-LanguagePack $Lang)) { return 'Failed' }
    if (@(Get-MissingCapabilities $Lang -RequiredOnly).Count -gt 0) { return 'Partial' }
    if ((Test-Component 'SettingsTranslation') -and -not (Test-LXP $Lang)) { return 'Partial' }
    return 'Complete'
}

# =====================================================================
#  Recovery after an interrupted run
# =====================================================================
function Invoke-Recovery($Prev) {
    Step 'Recovering from an interrupted run'
    Write-Host "    The previous run stopped during: $($Prev.Phase)  (last activity: $($Prev.Updated))"

    # 1. Let servicing work started by the previous run finish - never kill it half-way
    $deadline = (Get-Date).AddMinutes(30)
    $hb = New-Heartbeat
    while ((Get-Process dism, DismHost -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        Step-Heartbeat $hb 'Waiting for the DISM operation left by the previous run'
    }
    if (Get-Process dism, DismHost -ErrorAction SilentlyContinue) {
        Warn 'A DISM operation is still running after 30 minutes. Restart Windows, then run the script again.'
    } else {
        Ok 'No servicing operation left running.'
    }
    Wait-ServicingIdle -Minutes 10

    # 2. Cancel interrupted downloads and remove temporary leftovers
    Get-BitsTransfer -ErrorAction SilentlyContinue | Where-Object {
        @($_.FileList | Where-Object {
            $_.LocalName -like "$StateRoot*" -or $_.LocalName -like "$CacheParent*" -or $_.LocalName -like "$LegacyStateRoot*"
        }).Count -gt 0
    } | Remove-BitsTransfer -ErrorAction SilentlyContinue
    Get-ChildItem -Path $StateRoot -Recurse -File -Filter 'BIT*.tmp' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $CacheParent -Recurse -File -Filter 'BIT*.tmp' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $TempRoot -Directory -Filter 'langpkg_*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $TempRoot -File -Filter 'dism_*.txt' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $env:TEMP -Directory -Filter 'langpkg_*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $env:TEMP -File -Filter 'dism_*.txt' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Ok 'Interrupted downloads and temporary files cleaned (cached files are re-checked by SHA1).'

    # 3. Services the previous run enabled are restored to disabled at the end of this run
    foreach ($s in @($Prev.ChangedServices)) {
        if ($s -and $script:changedServices -notcontains $s) { $script:changedServices += "$s" }
    }

    # 4. Language packages left half-installed or waiting for a restart
    Write-Host '    Checking language packages for broken states...'
    $pkgs = @(Get-WindowsPackage -Online -LogPath (New-OperationLogPath 'RecoveryPackages') -ErrorAction SilentlyContinue | Where-Object {
        $_.PackageName -match 'LanguagePack|LanguageFeatures' -and
        "$($_.PackageState)" -in 'PartiallyInstalled', 'InstallPending', 'UninstallPending'
    })
    foreach ($pk in $pkgs) {
        $state = "$($pk.PackageState)"
        if ($state -eq 'PartiallyInstalled') {
            Write-Host "    Removing half-installed package: $($pk.PackageName)"
            try {
                Remove-WindowsPackage -Online -PackageName $pk.PackageName -NoRestart -LogPath (New-OperationLogPath 'RecoveryRemove') -ErrorAction Stop | Out-Null
                Ok 'Removed; it will be installed again cleanly.'
            } catch {
                Warn "Could not remove it: $($_.Exception.Message)"
                $script:PendingFromPrevious = $true
            }
        } else {
            Warn "$($pk.PackageName) is waiting for a restart ($state)."
            $script:PendingFromPrevious = $true
        }
    }
    $capsPending = @(Get-WindowsCapability -Online -LogPath (New-OperationLogPath 'RecoveryCapabilities') -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -like 'Language.*' -and "$($_.State)" -in 'InstallPending', 'UninstallPending'
    })
    if ($capsPending.Count -gt 0) {
        Warn "$($capsPending.Count) language feature(s) are waiting for a restart."
        $script:PendingFromPrevious = $true
    }
    if ($pkgs.Count -eq 0 -and $capsPending.Count -eq 0) { Ok 'No broken language packages found.' }

    # Only auto-repair when the previous run stopped during servicing or left broken packages.
    $script:AutoRepair = ([string]$Prev.Phase -match '^(Install:|Component store)') -or ($pkgs.Count -gt 0) -or ($capsPending.Count -gt 0)

    # 6. Remove a stale resume task (unless this run is that task)
    if (-not $Resume) { Unregister-ScheduledTask -TaskName $ResumeTaskName -Confirm:$false -ErrorAction SilentlyContinue }

    Update-PackageCache
    Update-CapCache
}

# =====================================================================
#  Menus
# =====================================================================
function Show-OperationMenu {
    while ($true) {
        Write-Host ''
        Write-Host (T 'OperationTitle') -ForegroundColor Cyan
        Write-Host (T 'OperationInstall')
        Write-Host (T 'OperationRemove')
        Write-Host (T 'OperationQuit')
        $choice = Read-Host (T 'ChoicePrompt')
        if ($choice -match '^\s*1\s*$') { return 'Install' }
        if ($choice -match '^\s*2\s*$') { return 'Remove' }
        if ($choice -match '^\s*[Qq]\s*$') { return 'Quit' }
        Warn (T 'InvalidChoice')
    }
}

function Show-LanguageMenu {
    while ($true) {
        Write-Host ''
        Write-Host (T 'LanguageTitle') -ForegroundColor Cyan
        for ($i = 0; $i -lt $SupportedKeys.Count; $i++) {
            $k     = $SupportedKeys[$i]
            $state = if (Test-LanguagePack $k) {
                         if ((Get-LangStatus $k) -ne 'Complete') { '[installed, incomplete]' } else { '[installed]' }
                     } else { '' }
            Write-Host ('    {0}) {1,-6}  {2,-26} {3}' -f ($i + 1), $k, $Supported[$k], $state)
        }
        Write-Host (T 'AllLanguages')
        Write-Host (T 'OperationQuit')
        $in = Read-Host (T 'LanguageHint')

        if ($in -match '^\s*[Qq]\s*$') { return @() }
        if ($in -match '^\s*[Aa]\s*$') { return $SupportedKeys }

        $nums = @($in -split '[,\s]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ } |
                  Where-Object { $_ -ge 1 -and $_ -le $SupportedKeys.Count } | Select-Object -Unique)
        if ($nums.Count -gt 0) { return @($nums | ForEach-Object { $SupportedKeys[$_ - 1] }) }
        Warn (T 'InvalidChoice')
    }
}

function Get-InstalledLanguageCapabilities([string]$Lang) {
    if ($null -eq $script:CapCache) { Update-CapCache }
    return @($script:CapCache | Where-Object {
        $_.State -eq 'Installed' -and (
            $_.Name -like "Language.*~~~$Lang~*" -or
            ($FontScripts[$Lang] -and $_.Name -like "Language.Fonts.$($FontScripts[$Lang])~*")
        )
    })
}

function Test-LanguageArtifacts([string]$Lang) {
    Update-PackageCache
    Update-CapCache
    return (Test-LanguagePack $Lang) -or (@(Get-InstalledLanguageCapabilities $Lang).Count -gt 0) -or (Test-LXP $Lang)
}

function Show-InstalledLanguageRemovalMenu {
    $options = @($SupportedKeys | Where-Object { $_ -ne 'en-US' -and (Test-LanguageArtifacts $_) })
    if ($options.Count -eq 0) {
        Ok (T 'NoRemovable')
        return @()
    }
    while ($true) {
        Write-Host ''
        Write-Host (T 'RemovalTitle') -ForegroundColor Cyan
        for ($i = 0; $i -lt $options.Count; $i++) {
            Write-Host ('    {0}) {1,-6}  {2}' -f ($i + 1), $options[$i], $Supported[$options[$i]])
        }
        Write-Host (T 'Cancel')
        $inputText = Read-Host (T 'RemovalHint')
        if ($inputText -match '^\s*[Qq]\s*$') { return @() }
        $numbers = @($inputText -split '[,\s]+' | Where-Object { $_ -match '^\d+$' } |
            ForEach-Object { [int]$_ } | Where-Object { $_ -ge 1 -and $_ -le $options.Count } | Select-Object -Unique)
        if ($numbers.Count -gt 0) { return @($numbers | ForEach-Object { $options[$_ - 1] }) }
        Warn (T 'InvalidChoice')
    }
}

function Get-CurrentDisplayLanguage {
    try {
        $override = Get-WinUILanguageOverride -ErrorAction Stop
        if ($override -and $override.Name) { return $override.Name }
    } catch { }
    try {
        $first = Get-WinUserLanguageList -ErrorAction Stop | Select-Object -First 1
        if ($first) { return $first.LanguageTag }
    } catch { }
    return $null
}

function Remove-LanguageArtifacts([string]$Lang) {
    Step "Removing $Lang ($($Supported[$Lang]))"
    $completedByLanguageCmdlet = $false
    $uninstallCommand = Get-Command Uninstall-Language -ErrorAction SilentlyContinue
    if ($uninstallCommand) {
        try {
            Invoke-LongCmd -Label "Uninstall language $Lang" -ArgList @($Lang) -Block {
                param($tag) Uninstall-Language -Language $tag -ErrorAction Stop | Out-Null
            }
            $completedByLanguageCmdlet = $true
            Ok 'Windows language removal command completed.'
        } catch { Warn "Windows language removal command failed: $($_.Exception.Message)" }
    }

    Update-CapCache
    $remainingCaps = @(Get-InstalledLanguageCapabilities $Lang)
    if ($remainingCaps.Count -gt 0 -and -not $completedByLanguageCmdlet) {
        foreach ($cap in $remainingCaps) {
            try {
                $removeLog = New-OperationLogPath 'RemoveCapability'
                Invoke-LongCmd -Label "Remove $($cap.Name)" -ArgList @($cap.Name, $removeLog) -Block {
                    param($name, $logPath) Remove-WindowsCapability -Online -Name $name -LogPath $logPath -ErrorAction Stop | Out-Null
                }
                Ok "Removed capability: $($cap.Name)"
            } catch { Fail "Could not remove capability $($cap.Name): $($_.Exception.Message)" }
        }
    }

    Update-PackageCache
    $tagPattern = [regex]::Escape($Lang.ToLower())
    $packages = @()
    if (-not $completedByLanguageCmdlet) { $packages = @(Get-WindowsPackage -Online -LogPath (New-OperationLogPath 'RemovalInventory') -ErrorAction SilentlyContinue | Where-Object {
        $_.PackageState -eq 'Installed' -and (
            $_.PackageName -match "Client-LanguagePack-Package.*~$tagPattern~" -or
            $_.PackageName -match "LanguageFeatures-.*-$tagPattern-Package"
        )
    }) }
    foreach ($package in $packages) {
        try {
            $removeLog = New-OperationLogPath 'RemovePackage'
            Invoke-LongCmd -Label "Remove package $($package.PackageName)" -ArgList @($package.PackageName, $removeLog) -Block {
                param($name, $logPath) Remove-WindowsPackage -Online -PackageName $name -NoRestart -LogPath $logPath -ErrorAction Stop | Out-Null
            }
            Ok "Removed package: $($package.PackageName)"
        } catch { Fail "Could not remove package $($package.PackageName): $($_.Exception.Message)" }
    }

    $appName = "Microsoft.LanguageExperiencePack$Lang"
    foreach ($provisioned in @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $appName })) {
        try {
            Remove-AppxProvisionedPackage -Online -PackageName $provisioned.PackageName -ErrorAction Stop | Out-Null
            Ok 'Removed provisioned Language Experience Pack.'
        } catch { Warn "Could not remove provisioned Language Experience Pack: $($_.Exception.Message)" }
    }
    foreach ($app in @(Get-AppxPackage -AllUsers -Name $appName -ErrorAction SilentlyContinue)) {
        try {
            Remove-AppxPackage -Package $app.PackageFullName -AllUsers -ErrorAction Stop
            Ok 'Removed Language Experience Pack app.'
        } catch { Warn "Could not remove Language Experience Pack app: $($_.Exception.Message)" }
    }

    Wait-ServicingIdle -Minutes 5
    Update-PackageCache
    Update-CapCache
    if (Test-LanguageArtifacts $Lang) {
        Warn "$Lang still has installed or pending language components. Restart Windows, then run removal again if you want to retry."
        return $false
    }
    if ($completedByLanguageCmdlet) { Ok "$Lang and its language components have been removed." }
    else { Ok "$Lang language packages have been removed." }
    return $true
}

function Show-DisplayMenu([string[]]$Chosen) {
    $options = @($SupportedKeys | Where-Object { $Chosen -contains $_ -or (Test-LanguagePack $_) })
    while ($true) {
        Write-Host ''
        Write-Host (T 'DisplayTitle') -ForegroundColor Cyan
        Write-Host (T 'KeepCurrent')
        for ($i = 0; $i -lt $options.Count; $i++) {
            Write-Host ('    {0}) {1,-6}  {2}' -f ($i + 1), $options[$i], $Supported[$options[$i]])
        }
        $in = Read-Host (T 'DisplayHint')
        if ([string]::IsNullOrWhiteSpace($in) -or $in.Trim() -eq '0') { return 'Keep' }
        if ($in.Trim() -match '^\d+$') {
            $n = [int]$in.Trim()
            if ($n -ge 1 -and $n -le $options.Count) { return $options[$n - 1] }
        }
        Warn (T 'InvalidChoice')
    }
}

# =====================================================================
#  UUP dump (exact build lookup) and downloads
# =====================================================================
function Invoke-UupApi([string]$Endpoint, [hashtable]$Query) {
    $qs  = ($Query.GetEnumerator() | ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join '&'
    $url = "$UupApi/$Endpoint" + $(if ($qs) { "?$qs" } else { '' })
    for ($i = 1; $i -le 4; $i++) {
        try {
            $r = Invoke-RestMethod -Uri $url -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
            if ($r.response.error) { throw "API error: $($r.response.error)" }
            return $r.response
        } catch {
            if ($i -lt 4) { Start-Sleep -Seconds (6 * $i); continue }
            throw
        }
    }
}

$script:UupCandidates = $null
$script:UupPreferred  = $null
$script:UupApprovedUbr = $null

function Get-UupCandidates {
    if ($null -ne $script:UupCandidates) { return $script:UupCandidates }
    Write-Host "    Looking up build $BuildMajor ($Arch)..."
    $resp   = Invoke-UupApi 'listid.php' @{ search = "$BuildMajor"; sortByDate = 1 }
    $builds = @($resp.builds)
    if ($builds.Count -eq 1 -and -not $builds[0].uuid) {
        $builds = @($builds[0].PSObject.Properties | ForEach-Object { $_.Value })
    }

    $script:UupCandidates = @($builds | Where-Object {
        $_.arch -eq $Arch -and
        $_.title -match 'Windows 1[01]' -and
        $_.title -notmatch 'Server|Azure|Hotpatch|Insider' -and
        $_.build -match "^$BuildMajor\.(\d+)"
    } | ForEach-Object {
        $null = $_.build -match '^\d+\.(\d+)'
        [pscustomobject]@{
            Uuid       = $_.uuid
            Title      = $_.title
            Build      = $_.build
            Ubr        = [int]$Matches[1]
            Diff       = [math]::Abs([int]$Matches[1] - $BuildUbr)
            Cumulative = [int]($_.title -match 'Cumulative')
        }
    } | Sort-Object Diff, Cumulative | Select-Object -First $MaxCandidates)

    return $script:UupCandidates
}

function Select-LangFiles($Files, [string]$Lang) {
    $lc   = [regex]::Escape($Lang.ToLower())
    $font = $FontScripts[$Lang]
    $archToken = [regex]::Escape($Arch)
    foreach ($p in $Files.PSObject.Properties) {
        $n = $p.Name
        if ($n -match 'WinPE') { continue }
        if ($n -match '-(amd64|arm64|x86)-' -and $n -notmatch "-$archToken-") { continue }
        $kind = $null
        if     ($n -match 'Client-LanguagePack-Package' -and $n -match $lc)                     { $kind = 'LP'  }
        elseif ($n -match "LanguageFeatures-(Basic|Handwriting|OCR|Speech|TextToSpeech)-$lc-") { $kind = 'FOD' }
        elseif ($font -and $n -match "LanguageFeatures-Fonts-$font-")                          { $kind = 'FOD' }
        elseif ($n -match 'LanguageExperiencePack' -and $n -match $lc)                         { $kind = 'LXP' }
        if ($kind -and (Test-ComponentSelectedForPackage $n)) {
            [pscustomobject]@{
                Name = $n; Kind = $kind; Url = $p.Value.url; Sha1 = $p.Value.sha1; Size = [int64]$p.Value.size
            }
        }
    }
}

function Find-UupFiles([string]$Lang) {
    $candidates = @(Get-UupCandidates)
    if ($script:UupPreferred) {
        $candidates = @($script:UupPreferred) + @($candidates | Where-Object { $_.Uuid -ne $script:UupPreferred.Uuid })
    }
    if ($candidates.Count -eq 0) { Fail "No compatible Windows $BuildMajor ($Arch) builds found."; return $null }

    $exactCandidates = @($candidates | Where-Object { $_.Ubr -eq $BuildUbr })
    $nearCandidates = @($candidates | Where-Object { $_.Ubr -ne $BuildUbr })
    if ($exactCandidates.Count -gt 0) {
        $files = Find-UupFilesInCandidates $exactCandidates $Lang
        if ($files) { return $files }
        if ($nearCandidates.Count -eq 0) { Fail "No Language Pack for $Lang found in an exact-build set."; return $null }
        Warn "No exact-build Language Pack was found for $Lang. Closest candidate is $($nearCandidates[0].Build) ($($nearCandidates[0].Title))."
    } elseif ($nearCandidates.Count -gt 0) {
        Warn "No UUP set matches build $BuildMajor.$BuildUbr exactly. Closest candidate is $($nearCandidates[0].Build) ($($nearCandidates[0].Title))."
    } else {
        Fail "No compatible Windows $BuildMajor ($Arch) builds found."
        return $null
    }

    if ($null -eq $script:UupApprovedUbr) {
        if ($Yes) {
            # Unattended runs never wait for input; a nearby build is not guaranteed to work.
            Warn 'Nearby UUP build not used in unattended mode; Windows Update will be used instead.'
            return $null
        }
        if (-not (Read-YesNo (T 'ConfirmNearby'))) {
            Warn 'Nearby UUP build declined.'
            return $null
        }
        $script:UupApprovedUbr = $nearCandidates[0].Ubr
    }
    $approvedCandidates = @($nearCandidates | Where-Object { $_.Ubr -eq $script:UupApprovedUbr })
    $files = Find-UupFilesInCandidates $approvedCandidates $Lang
    if ($files) { return $files }
    Fail "No Language Pack for $Lang found in the approved nearby build."
    return $null
}

function Find-UupFilesInCandidates($Candidates, [string]$Lang) {
    foreach ($c in $Candidates) {
        Write-Host "    Checking: $($c.Title)"
        try {
            $resp = Invoke-UupApi 'get.php' @{ id = $c.Uuid; lang = $Lang.ToLower() }
        } catch {
            Warn "Lookup failed: $($_.Exception.Message)"
            continue
        }
        $sel = @(Select-LangFiles $resp.files $Lang)
        if ($sel | Where-Object Kind -eq 'LP') {
            $script:UupPreferred = $c
            Ok "Using files from build $($c.Build)$(if ($c.Ubr -eq $BuildUbr) { ' (exact UBR match)' } else { ' (nearby build approved)' })."
            return $sel
        }
        Start-Sleep -Seconds 2
    }
    return $null
}

# =====================================================================
#  Local provider: a folder or a mounted ISO used as the package repository
# =====================================================================
$script:LocalRoot  = $null
$script:MountedIso = $null

function Resolve-LocalSource([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try { $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }
    catch { $full = $Path }
    if (-not (Test-Path -LiteralPath $full)) { Fail "Source path not found: $full"; return $null }

    if (Test-Path -LiteralPath $full -PathType Leaf) {
        if ($full -notlike '*.iso') {
            Fail "Source path must be a folder or an .iso file: $full"
            return $null
        }
        try {
            $img = Mount-DiskImage -ImagePath $full -PassThru -ErrorAction Stop
            $letter = ($img | Get-Volume -ErrorAction Stop).DriveLetter
            if (-not $letter) { throw 'the mounted image has no drive letter' }
            $script:MountedIso = $full
            Ok "Mounted $([IO.Path]::GetFileName($full)) as ${letter}:"
            return "${letter}:\"
        } catch {
            Fail "Could not mount the ISO: $($_.Exception.Message)"
            return $null
        }
    }
    Ok "Using the local package repository: $full"
    return $full
}

function Close-LocalSource {
    if (-not $script:MountedIso) { return }
    try { Dismount-DiskImage -ImagePath $script:MountedIso -ErrorAction Stop | Out-Null } catch { }
    $script:MountedIso = $null
}

function Find-LocalFiles([string]$Lang) {
    if (-not $script:LocalRoot) { return @() }
    $lc        = [regex]::Escape($Lang.ToLower())
    $font      = $FontScripts[$Lang]
    $archToken = [regex]::Escape($Arch)
    $found = @(Get-ChildItem -LiteralPath $script:LocalRoot -Recurse -File -ErrorAction SilentlyContinue |
               Where-Object { $_.Extension -in '.cab', '.esd', '.appx', '.msix' })
    $sel = @()
    foreach ($f in $found) {
        $n = $f.Name
        if ($n -match 'WinPE') { continue }
        if ($n -match '-(amd64|arm64|x86)-' -and $n -notmatch "-$archToken-") { continue }
        $kind = $null
        if     ($n -match '(?i)Client-Language-?Pack' -and $n -match $lc)                   { $kind = 'LP'  }
        elseif ($n -match "(?i)LanguageFeatures-(Basic|Handwriting|OCR|Speech|TextToSpeech)-$lc-") { $kind = 'FOD' }
        elseif ($font -and $n -match "(?i)LanguageFeatures-Fonts-$font-")                   { $kind = 'FOD' }
        elseif ($n -match '(?i)LanguageExperiencePack' -and $n -match $lc)                  { $kind = 'LXP' }
        if ($kind -and (Test-ComponentSelectedForPackage $n)) {
            $sel += [pscustomobject]@{ Name = $n; Kind = $kind; Path = $f.FullName; Size = [int64]$f.Length }
        }
    }
    return $sel
}

function Save-LocalFile($File, [string]$Dir) {
    $dest = Join-Path $Dir $File.Name
    if (Test-Path -LiteralPath $dest) { Ok "Already copied: $($File.Name)"; return $dest }
    try {
        Copy-Item -LiteralPath $File.Path -Destination $dest -Force -ErrorAction Stop
        Ok "Copied from the local source: $($File.Name)"
        return $dest
    } catch {
        Fail "Could not copy $($File.Name): $($_.Exception.Message)"
        return $null
    }
}

function Save-LangFile($File, [string]$Dir) {
    $dest = Join-Path $Dir $File.Name
    if (Test-Path $dest) {
        if (-not $File.Sha1 -or (Get-FileHash $dest -Algorithm SHA1).Hash -eq $File.Sha1) { Ok "Already downloaded: $($File.Name)"; return $dest }
        Warn "Incomplete or damaged file found, downloading again: $($File.Name)"
        Remove-Item $dest -Force
    }
    $mb      = [math]::Round($File.Size / 1MB, 1)
    $useBits = [bool]((Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) -and (Get-Service BITS -ErrorAction SilentlyContinue))
    Write-Host "    Downloading $($File.Name) ($mb MB)..."
    for ($i = 1; $i -le 3; $i++) {
        $job = $null
        try {
            if ($useBits -and $i -eq 1) {
                $job = Start-BitsTransfer -Source $File.Url -Destination $dest -Asynchronous -DisplayName "Language package: $($File.Name)" -ErrorAction Stop
                $jobId = $job.JobId
                if (-not $jobId) { throw 'BITS did not return a transfer job ID.' }
                $bitsDeadline = (Get-Date).AddMinutes(30)
                while ($job.JobState -in 'Queued','Connecting','Transferring','TransientError') {
                    if ((Get-Date) -ge $bitsDeadline) { throw 'BITS download timed out after 30 minutes' }
                    $job = Get-BitsTransfer -JobId $jobId -ErrorAction Stop
                    $total = [double]$job.BytesTotal
                    $done = [double]$job.BytesTransferred
                    $pct = if ($total -gt 0) { [math]::Min(100, [int](100 * $done / $total)) } else { 0 }
                    Write-Progress -Activity "Downloading $($File.Name)" -Status ("{0:N1} / {1:N1} MB ({2}%)" -f ($done / 1MB), ($total / 1MB), $pct) -PercentComplete $pct
                    Start-Sleep -Seconds 1
                }
                if ($job.JobState -ne 'Transferred') { throw "BITS transfer ended in state $($job.JobState): $($job.ErrorDescription)" }
                Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
                $job = $null
                Write-Progress -Activity "Downloading $($File.Name)" -Completed
            } else {
                $request = [Net.HttpWebRequest]::Create($File.Url)
                $request.Method = 'GET'; $request.Timeout = 1800000; $request.ReadWriteTimeout = 1800000
                $response = $request.GetResponse()
                $inputStream = $response.GetResponseStream()
                $outputStream = [IO.File]::Open($dest, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try {
                    $buffer = New-Object byte[] 1048576; [int64]$received = 0; $total = [int64]$response.ContentLength
                    while (($read = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        $outputStream.Write($buffer, 0, $read); $received += $read
                        $pct = if ($total -gt 0) { [math]::Min(100, [int](100 * $received / $total)) } else { 0 }
                        $totalText = if ($total -gt 0) { '{0:N1} MB' -f ($total / 1MB) } else { 'unknown size' }
                        Write-Progress -Activity "Downloading $($File.Name)" -Status ("{0:N1} MB / {1} ({2}%)" -f ($received / 1MB), $totalText, $pct) -PercentComplete $pct
                    }
                } finally {
                    if ($outputStream) { $outputStream.Dispose() }; if ($inputStream) { $inputStream.Dispose() }; if ($response) { $response.Dispose() }
                    Write-Progress -Activity "Downloading $($File.Name)" -Completed
                }
            }
            if ($File.Size -gt 0 -and (Get-Item $dest).Length -ne $File.Size) { throw 'Downloaded file size does not match UUP metadata' }
            if ($File.Sha1 -and (Get-FileHash $dest -Algorithm SHA1).Hash -ne $File.Sha1) { throw 'SHA1 mismatch' }
            Ok 'Downloaded and verified.'
            return $dest
        } catch {
            Warn "Attempt $i failed: $($_.Exception.Message)"
            if ($job) { Remove-BitsTransfer -BitsJob $job -Confirm:$false -ErrorAction SilentlyContinue; $job = $null }
            Remove-Item $dest -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds (4 * $i)
        }
    }
    Fail "Could not download $($File.Name)."
    return $null
}

# =====================================================================
#  Install routines
# =====================================================================
function Register-LXPForUser([string]$Lang) {
    # Registers an already provisioned LXP for the current user (Settings app translation)
    if (Test-LXP $Lang) { return $true }
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -eq "Microsoft.LanguageExperiencePack$Lang" } |
            Sort-Object Version -Descending | Select-Object -First 1
    if (-not $prov) { return $false }
    $loc      = [Environment]::ExpandEnvironmentVariables("$($prov.InstallLocation)")
    $manifest = if (Test-Path $loc -PathType Container) { Join-Path $loc 'AppxManifest.xml' } else { $loc }
    try {
        Add-AppxPackage -Register $manifest -DisableDevelopmentMode -ForceApplicationShutdown -ErrorAction Stop
        Ok 'LXP registered for the current user (Settings app translation).'
        return $true
    } catch {
        Warn "LXP registration failed: $($_.Exception.Message)"
        return $false
    }
}

function Install-LangFile([string]$Path, [string]$Kind) {
    if ($Kind -eq 'LXP') {
        try {
            Add-AppxProvisionedPackage -Online -PackagePath $Path -SkipLicense -ErrorAction Stop | Out-Null
            Ok 'LXP provisioned for all users.'
        } catch {
            Warn "LXP provisioning failed: $($_.Exception.Message)"
        }
        try {
            Add-AppxPackage -Path $Path -ForceApplicationShutdown -ErrorAction Stop
            Ok 'LXP registered for the current user (Settings app translation).'
            return $true
        } catch {
            Fail "LXP registration for the current user failed: $($_.Exception.Message)"
            return $false
        }
    }

    # Language-pack .esd files are real servicing packages (MSWIM container) and the DISM
    # package manager installs them directly; expand.exe cannot open such a file at all.
    $r = Invoke-Dism -Arguments @('/Online', '/Add-Package', "/PackagePath:$Path") -Quiet
    if ($r.Ok) { return $true }

    if ($Path -like '*.esd') {
        # Rare cab-style .esd: extract its .cab payload and install that instead.
        New-Item -Path $TempRoot -ItemType Directory -Force | Out-Null
        $tmp = Join-Path $TempRoot ('langpkg_' + [guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $expand = Start-Process -FilePath "$env:windir\System32\expand.exe" `
                -ArgumentList @('-F:*', "`"$Path`"", "`"$tmp`"") -NoNewWindow -PassThru -Wait
            $cabs = @(Get-ChildItem -Path $tmp -Recurse -File -Filter '*.cab' -ErrorAction SilentlyContinue)
            foreach ($cab in $cabs) {
                $r = Invoke-Dism -Arguments @('/Online', '/Add-Package', "/PackagePath:$($cab.FullName)") -Quiet
                if ($r.Ok) { return $true }
            }
            $hex = if ($r) { '{0:X8}' -f $r.Code } else { 'unknown' }
            Fail "DISM could not install $([IO.Path]::GetFileName($Path)) (0x$hex); expand found $($cabs.Count) cabinet(s)."
            if ($r) { Show-DismDetail $r.Output }
            return $false
        } finally {
            Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Busy / in use / access denied right after another package: wait for servicing and retry once
    if (-not $r) { return $false }
    $hex = '{0:X8}' -f $r.Code
    if ($hex -in '00000005', '80070005', '800F082F', '80070020', '800706BE') {
        Write-Host '    Servicing busy; waiting and retrying...' -ForegroundColor Gray
        Wait-ServicingIdle
        Start-Sleep -Seconds 10
        $r = Invoke-Dism -Arguments @('/Online', '/Add-Package', "/PackagePath:$Path") -Quiet
        if ($r.Ok) { return $true }
        $hex = '{0:X8}' -f $r.Code
    }

    Fail "DISM failed: 0x$hex - $(Get-ErrorHint $hex)"
    Show-DismDetail $r.Output
    return $false
}

function Install-CapabilityFallback([string]$Lang, [string]$SourceDir) {
    # Second route for features: the capability installer (local files first, then Windows Update)
    Update-CapCache
    $script:WuFeatureUnavailable = $false
    $missing = @(Get-MissingCapabilities $Lang)
    if ($missing.Count -gt 0) {
        Write-Host ("    {0} language feature(s) still missing; local files are used first." -f $missing.Count) -ForegroundColor Gray
    }
    foreach ($c in $missing) {
        $done = $false
        $capLog = New-OperationLogPath 'InstallCapability'
        if ($SourceDir) {
            try {
                Add-WindowsCapability -Online -Name $c.Name -Source $SourceDir -LimitAccess -LogPath $capLog -ErrorAction Stop | Out-Null
                $done = Test-CapabilityInstalled $c.Name
                if ($done) { Ok "Feature installed from local files: $($c.Name)" }
                else { Warn "The local package source did not install $($c.Name)." }
            } catch { Warn "Local package source failed for $($c.Name): $($_.Exception.Message)" }
        }
        if (-not $done -and $script:WuFeatureUnavailable) {
            Warn "Skipping Windows Update for $($c.Name): it has no source for this build right now, and retrying would only wait several minutes to fail again."
        }
        if (-not $done -and -not $script:WuFeatureUnavailable -and $Source -eq 'WindowsUpdate' -and (Get-Service wuauserv -ErrorAction SilentlyContinue)) {
            try {
                Invoke-LongCmd -Label "Feature $($c.Name)" -ArgList @($c.Name, $capLog) -Block {
                    param($n, $logPath) Add-WindowsCapability -Online -Name $n -LogPath $logPath -ErrorAction Stop | Out-Null
                }
                $done = Test-CapabilityInstalled $c.Name
                if ($done) { Ok "Feature installed through Windows Update: $($c.Name)" }
            } catch {
                $msg = "$($_.Exception.Message)"
                Warn "Windows Update could not install $($c.Name): $msg"
                # No source for this build: every further feature fails the same way after
                # another 5-16 minute wait, so stop asking for the rest of this language.
                if ($msg -match '(?i)0x800f081f|0x800f0954|0x800f0906|source files could not be found') {
                    $script:WuFeatureUnavailable = $true
                }
            }
        }
        if (-not $done) {
            if ($c.Name -like 'Language.Fonts.*') { Warn "Optional feature not installed: $($c.Name)" }
            else { Fail "Feature still missing: $($c.Name)" }
        }
    }
    Update-CapCache
}

function Install-ViaWindowsUpdate([string]$Lang) {
    Warn 'Using Windows Update: this provider is slow (10-40 minutes per language) and is only used because -Source WindowsUpdate was requested.'
    if (-not (Get-Service wuauserv -ErrorAction SilentlyContinue)) { Warn 'Windows Update service is missing.'; return $false }
    $needLp  = -not (Test-LanguagePack $Lang)
    $needLxp = (Test-Component 'SettingsTranslation') -and -not (Test-LXP $Lang)
    $hasCmd  = [bool](Get-Command Install-Language -ErrorAction SilentlyContinue)

    if ($needLp -or $needLxp) {
        if ($hasCmd) {
            Write-Host '    Downloading and installing via Windows Update. This can take 10-40 minutes.'
            Write-Host '    Progress is shown every minute; please do not close this window.'
            try {
                Invoke-LongCmd -Label "Windows Update ($Lang)" -ArgList @($Lang) -Block {
                    param($l) Install-Language -Language $l -ErrorAction Stop | Out-Null
                }
                Ok 'Windows Update install finished.'
            } catch {
                Warn "Windows Update failed: $($_.Exception.Message)"
                if ("$($_.Exception.Message)" -match '0x([0-9A-Fa-f]{8})') { Warn (Get-ErrorHint $Matches[1].ToUpper()) }
            }
            Update-PackageCache
            if ((Test-Component 'SettingsTranslation') -and -not (Test-LXP $Lang)) { $null = Register-LXPForUser $Lang }
        } elseif ($needLp) {
            Warn 'Install-Language is not available on this build; the Language Pack needs the direct download route.'
            return $false
        } elseif ($needLxp) {
            if (-not (Register-LXPForUser $Lang)) {
                Warn "Settings translation missing: install '$($Supported[$Lang]) Local Experience Pack' from Microsoft Store."
            }
        }
    }

    if (Test-LanguagePack $Lang) { Install-CapabilityFallback $Lang $null }
    return (Test-LanguagePack $Lang)
}

function Install-Downloaded($Plan) {
    $baseFiles = @($Plan.Files | Where-Object { $_.Kind -in 'LP','LXP' })
    foreach ($f in $baseFiles) {
        Save-State "Install: $($Plan.Language) - $($f.Name)"
        Write-Host "    Installing $($f.Kind): $($f.Name)"
        if (Install-LangFile $f.Path $f.Kind) {
            Ok 'Installed.'
            if ($f.Kind -eq 'LP') { Wait-ServicingIdle }
        } elseif ($f.Kind -eq 'LP') {
            Fail 'The base Language Pack could not be installed; language features will be skipped.'
            return $false
        }
    }
    Update-PackageCache
    if (-not (Test-LanguagePack $Plan.Language)) { return $false }

    Update-CapCache
    if (@(Get-MissingCapabilities $Plan.Language).Count -gt 0) {
        Write-Host '    Installing language features through Windows capability servicing.'
        Write-Host '    Downloaded feature packages are installed from the local files.' -ForegroundColor Gray
        $fodFiles = @($Plan.Files | Where-Object { $_.Kind -eq 'FOD' -and (Test-Path -LiteralPath $_.Path) })
        # The downloaded feature cabinets are ordinary servicing packages. Installing them
        # directly is local work that takes seconds; the capability route with -Source still
        # consults Windows Update and can hang for many minutes per feature.
        $installedFromFiles = 0
        foreach ($fodFile in $fodFiles) {
            if (-not (Test-OfflineFeaturePackage $fodFile.Path $Plan.Language)) { continue }
            Save-State "Install: $($Plan.Language) - $($fodFile.Name)"
            Write-Host "    Installing feature: $($fodFile.Name)"
            if (Install-LangFile $fodFile.Path 'FOD') { $installedFromFiles++ }
            else { Warn "Local feature package did not install: $($fodFile.Name)" }
        }
        if ($installedFromFiles -gt 0) {
            Write-Host ("    Installed {0} language feature package(s) from the downloaded files." -f $installedFromFiles) -ForegroundColor Green
            Update-CapCache
        }
        $dir = if ($fodFiles.Count -gt 0) { Split-Path $fodFiles[0].Path } else { $null }
        if (-not $dir) { Warn 'No local feature package is available for this language.' }
        Install-CapabilityFallback $Plan.Language $dir
    }
    return $true
}

function Set-WelcomeScreenLanguage([string]$Lang) {
    # Works on Windows 10 and 11: the documented intl.cpl XML route
    $fallback = if ($Lang -ne 'en-US') { '<gs:MUIFallback Value="en-US"/>' } else { '' }
    $xml = @"
<gs:GlobalizationServices xmlns:gs="urn:longhornGlobalizationUnattend">
  <gs:UserList>
    <gs:User UserID="Current" CopySettingsToDefaultUserAcct="true" CopySettingsToSystemAcct="true"/>
  </gs:UserList>
  <gs:MUILanguagePreferences>
    <gs:MUILanguage Value="$Lang"/>
    $fallback
  </gs:MUILanguagePreferences>
  <gs:UserLocale>
    <gs:Locale Name="$Lang" SetAsCurrent="true"/>
  </gs:UserLocale>
</gs:GlobalizationServices>
"@
    New-Item -Path $TempRoot -ItemType Directory -Force | Out-Null
    $path = Join-Path $TempRoot 'lang_copy_settings.xml'
    [IO.File]::WriteAllText($path, $xml, [Text.Encoding]::UTF8)
    Start-Process -FilePath control.exe -ArgumentList "intl.cpl,,/f:`"$path`"" -Wait
    Start-Sleep -Seconds 5
    Remove-Item $path -Force -ErrorAction SilentlyContinue
}

# =====================================================================
#  Resume after restart
# =====================================================================
function Register-Resume([string[]]$Langs, [string]$Display = 'Keep') {
    $dst = Join-Path $StateRoot 'Install-WindowsLanguage.ps1'
    New-Item -Path $StateRoot -ItemType Directory -Force | Out-Null
    if ($PSCommandPath -ne $dst) { Copy-Item -Path $PSCommandPath -Destination $dst -Force }

    $user   = "$env:USERDOMAIN\$env:USERNAME"
    $arg    = "-NoProfile -ExecutionPolicy Bypass -File `"$dst`" -Languages $($Langs -join ',') -DisplayLanguage $Display -Source $Source -Components $($script:SelectedComponents -join ',') -Yes -Resume"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $trig   = New-ScheduledTaskTrigger -AtLogOn -User $user
    $princ  = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $ResumeTaskName -Action $action -Trigger $trig -Principal $princ -Force | Out-Null
    Ok 'The script will continue automatically after the next sign-in.'
}

# =====================================================================
#  Services
# =====================================================================
function Enable-RequiredServices {
    foreach ($name in @('TrustedInstaller', 'BITS', 'wuauserv', 'UsoSvc')) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($null -eq $svc) {
            if ($name -eq 'TrustedInstaller') { Fail 'TrustedInstaller is missing: Windows servicing cannot work. Only a repair install fixes this.' }
            else { Warn "'$name' missing (modified build)." }
            continue
        }
        if ($svc.StartType -eq 'Disabled') {
            & sc.exe config $name start= demand 2>&1 | Out-Null
            if ((Get-Service -Name $name).StartType -eq 'Disabled') {
                Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -Name Start -Value 3 -Type DWord -ErrorAction SilentlyContinue
            }
            if ((Get-Service -Name $name).StartType -eq 'Disabled') {
                Fail "'$name' could not be enabled: the service is locked (e.g. by a Windows Update blocking tool)."
                Warn "Language features cannot install while '$name' is locked. Unlock it in that tool, then rerun."
            } else {
                if ($script:changedServices -notcontains $name) { $script:changedServices += $name }
                $script:StateDirty = $true
                Ok "Temporarily enabled '$name'."
            }
        }
    }
    Save-State 'Services prepared'
}

function Start-InstallServices {
    # Language features are processed through the Windows Update agent, even from local files.
    # A disabled or stopped wuauserv gives "Access is denied" (0x80070005).
    foreach ($name in @('wuauserv', 'BITS', 'TrustedInstaller')) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        if ($svc.Status -ne 'Running') { $script:StateDirty = $true; Start-Service -Name $name -ErrorAction SilentlyContinue }
        $svc = Get-Service -Name $name
        if ($svc.Status -eq 'Running') { Ok "'$name' running." }
        else { Fail "'$name' could not be started ($($svc.StartType)). Features will likely fail with Access denied." }
    }
}

function Restore-Services([switch]$PreserveLanguagePolicies) {
    if ($LeaveServicesEnabled) { Warn 'LeaveServicesEnabled was requested; temporary service changes will be retained.' }
    if (-not $script:OriginalSystemState) { return }
    if (-not $script:StateDirty) {
        # This run did not start, stop or reconfigure anything (for example: no language was
        # selected). Restoring here used to re-start BITS and turn a quick exit into a
        # two-minute wait, so there is simply nothing to undo.
        return
    }
    if ($PreserveLanguagePolicies) {
        # The run deliberately disabled the cleanup tasks and set the language policies;
        # restoring them here would undo that protection, so only services are restored.
        Step 'Restoring original service states (language policies and tasks are kept)'
        Restore-SystemState $script:OriginalSystemState -SkipServices:$LeaveServicesEnabled -PreserveLanguageProtection
        Ok 'Service states restored; language-cleanup protection stays in place.'
    } else {
        Step 'Restoring original services, policies, and scheduled-task states'
        Restore-SystemState $script:OriginalSystemState -SkipServices:$LeaveServicesEnabled
        Ok 'Original policy and task settings restored.'
    }
}

function Exit-Script([int]$Code = 0) {
    try { Close-LocalSource } catch { }
    Set-CtrlCBlocked $false
    try { Stop-Transcript | Out-Null } catch { }
    Exit-SingleInstance
    Wait-Exit
    exit $Code
}

# =====================================================================
#  Start
# =====================================================================
New-Item -Path $LogRoot,$TempRoot,$CacheParent,$StateRoot -ItemType Directory -Force | Out-Null
$logFile = Join-Path $LogRoot "LanguageInstall_$(Get-Date -Format yyyyMMdd_HHmmss).log"
Start-Transcript -Path $logFile -Force | Out-Null

$cv          = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$BuildMajor  = [int]$cv.CurrentBuild
$BuildUbr    = [int]$cv.UBR
$edition     = $cv.EditionID
$productName = "$($cv.ProductName)"
if ($BuildMajor -ge 22000) { $productName = $productName -replace 'Windows 10', 'Windows 11' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$rawArch     = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
$Arch        = switch ($rawArch) { 'AMD64' { 'amd64' } 'ARM64' { 'arm64' } default { 'x86' } }
$CacheRoot   = Join-Path $CacheParent "$BuildMajor.$BuildUbr-$Arch"

Write-Host ''
Write-Host '=================================================================' -ForegroundColor Cyan
Write-Host '   Windows Language Installer  -  ar-SA / en-US / tr-TR / ru-RU' -ForegroundColor Cyan
Write-Host '=================================================================' -ForegroundColor Cyan
Write-Host "    Version : $ScriptVersion"
Write-Host "    Windows : $productName $($cv.DisplayVersion)"
Write-Host "    Build   : $BuildMajor.$BuildUbr ($Arch)"
Write-Host "    Edition : $edition"

# ---------------- single instance + interrupted-run detection ----------------
$prev = Get-PreviousState
if ($prev) {
    $other = Get-Process -Id ([int]$prev.Pid) -ErrorAction SilentlyContinue |
             Where-Object { $_.ProcessName -match '^powershell' -and $_.Id -ne $PID }
    if ($other -and $prev.ProcessStartedUtc) {
        try {
            $recordedStart = [datetime]::Parse($prev.ProcessStartedUtc).ToUniversalTime()
            $actualStart = $other.StartTime.ToUniversalTime()
            if ([math]::Abs(($actualStart - $recordedStart).TotalSeconds) -gt 2) { $other = $null }
        } catch { $other = $null }
    }
    if ($other) {
        Fail "Another copy of this script is already running (process $($prev.Pid)). Wait for it to finish or close it first."
        Exit-Script 1
    }
}

if (-not $DryRun -and -not (Enter-SingleInstance)) {
    Fail 'Another copy of this installer is already running. Close it and try again.'
    Exit-Script 1
}

$legacyBuildCache = Join-Path $LegacyStateRoot "$BuildMajor.$BuildUbr-$Arch"
if (-not $DryRun -and -not (Test-Path $CacheRoot) -and (Test-Path $legacyBuildCache)) {
    try {
        New-Item -Path $CacheParent -ItemType Directory -Force | Out-Null
        Copy-Item -Path $legacyBuildCache -Destination $CacheRoot -Recurse -Force -ErrorAction Stop
        Ok "Migrated the existing verified-download cache beside the script: $CacheRoot"
    } catch { Warn "Could not migrate the old download cache; the required files will be downloaded again. $($_.Exception.Message)" }
}

if ($Resume) {
    Write-Host "`n    Continuing the installation after restart..." -ForegroundColor Cyan
    Unregister-ScheduledTask -TaskName $ResumeTaskName -Confirm:$false -ErrorAction SilentlyContinue
}

if ($edition -match 'SingleLanguage') {
    Fail "'Single Language' edition: Windows blocks extra display languages by license."
    Warn 'Upgrade to Home or Pro first (Settings > System > Activation > Change product key), then rerun.'
    Exit-Script 1
}

if ($prev -and $prev.OriginalState) { $script:OriginalSystemState = $prev.OriginalState }
if (-not $script:OriginalSystemState) { $script:OriginalSystemState = Capture-SystemState }
if ($prev -and -not $DryRun) {
    $prevAge = $null
    try { $prevAge = (Get-Date) - [datetime]::Parse("$($prev.Updated)") } catch { }
    if ($prevAge -and $prevAge.TotalHours -gt 24) {
        # Nothing can still be half-installed after a day; replaying that recovery only
        # delays this run with extra DISM inventories and servicing waits.
        Warn "Ignoring a run journal from $($prev.Updated): too old to be an interrupted run."
        Clear-State
    } else {
        Invoke-Recovery $prev
    }
}
Save-State 'Started'

# ---------------- choose languages ----------------
Write-Host "`n    Reading installed languages..."
Update-PackageCache
Update-CapCache
if ($DryRun -and $script:InventoryUnavailable) {
    Warn 'Dry run without elevation: installed package state is unknown, so the plan may list packages that are already installed.'
}

if ($interactiveLang -and -not $UninstallLanguages) {
    $operation = Show-OperationMenu
    if ($operation -eq 'Quit') {
        Clear-State
        Exit-Script 0
    }
    if ($operation -eq 'Remove') { $UninstallLanguages = $true }
}

if ($UninstallLanguages) {
    if ($PSBoundParameters.ContainsKey('Languages')) {
        $Languages = @($Languages -split '[,\s]+' | Where-Object { $_.Trim() } | ForEach-Object {
            $resolved = Resolve-Lang $_
            if ($resolved) { $resolved } else { Warn "Unsupported language skipped: $_" }
        } | Select-Object -Unique)
    } else {
        $Languages = @(Show-InstalledLanguageRemovalMenu)
    }
    $Languages = @($Languages | Where-Object {
        if ($_ -eq 'en-US') { Warn 'English (United States) is built into Windows and cannot be removed by this script.'; $false }
        else { $true }
    })
    if ($Languages.Count -eq 0) {
        Warn 'No removable languages selected.'
        Restore-Services
        Clear-State
        Exit-Script 0
    }
    $currentUiLanguage = Get-CurrentDisplayLanguage
    if ($currentUiLanguage -and $Languages -contains $currentUiLanguage) {
        Fail "Cannot remove $currentUiLanguage while it is the current display language. Switch to another installed display language, sign out, then retry."
        Restore-Services
        Clear-State
        Exit-Script 1
    }
    Write-Host "`n    Selected for removal: $($Languages -join ', ')"
    Write-Host '    This removes installed language packs and their language components.' -ForegroundColor Yellow
    if (-not (Read-YesNo (T 'ConfirmRemove'))) {
        Warn 'Removal cancelled.'
        Restore-Services
        Clear-State
        Exit-Script 0
    }
    $removeCachedFiles = [bool]$CleanCache
    if (-not $CleanCache -and -not $Yes) {
        $removeCachedFiles = Read-YesNo (T 'ConfirmCache')
    }
    if ($DryRun) {
        Write-Host ''
        Write-Host "    $(T 'DryRunBanner')" -ForegroundColor Yellow
        Exit-Script 0
    }
    Step 'Preparing Windows servicing for package removal'
    Enable-RequiredServices
    Start-InstallServices
    $removalFailures = @()
    foreach ($languageToRemove in $Languages) {
        Save-State "Remove: $languageToRemove"
        if (-not (Test-LanguageArtifacts $languageToRemove)) {
            Ok "$languageToRemove has no installed language packages."
            continue
        }
        if (-not (Remove-LanguageArtifacts $languageToRemove)) { $removalFailures += $languageToRemove }
        elseif ($removeCachedFiles) {
            $languageCache = Join-Path $CacheRoot $languageToRemove
            if (Test-Path $languageCache) { Remove-Item -LiteralPath $languageCache -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    Restore-Services
    Clear-State
    if ($removalFailures.Count -gt 0) {
        Fail "Some language packages remain: $($removalFailures -join ', '). Check the log and restart before retrying."
        Exit-Script 1
    }
    Ok 'Selected language packages have been removed.'
    Exit-Script 0
}

if ($interactiveLang) {
    $Languages = @(Show-LanguageMenu)
} else {
    $Languages = @($Languages -split ',' | Where-Object { $_.Trim() } | ForEach-Object {
        $r = Resolve-Lang $_
        if ($r) { $r } else { Warn "Unsupported language skipped: $_" }
    } | Select-Object -Unique)
}

if ($Languages.Count -eq 0) {
    Warn 'No languages selected. Nothing to do.'
    Restore-Services
    Clear-State
    Exit-Script 0
}

if ($interactiveDisplay) {
    $DisplayLanguage = Show-DisplayMenu $Languages
} elseif ([string]::IsNullOrWhiteSpace($DisplayLanguage) -or $DisplayLanguage -eq 'Keep') {
    $DisplayLanguage = 'Keep'
} else {
    $resolved = Resolve-Lang $DisplayLanguage
    if (-not $resolved) { Fail "DisplayLanguage must be one of: $($SupportedKeys -join ', '), Keep"; Clear-State; Exit-Script 1 }
    $DisplayLanguage = $resolved
}
$keepDisplay = $DisplayLanguage -eq 'Keep'
if (-not $keepDisplay -and $Languages -notcontains $DisplayLanguage -and -not (Test-LanguagePack $DisplayLanguage)) {
    $Languages = @($DisplayLanguage) + $Languages
}

Write-Host ''
Write-Host "    Languages : $($Languages -join ', ')"
Write-Host "    Display   : $(if ($keepDisplay) { 'keep current' } else { $DisplayLanguage })"
Write-Host "    Source    : $Source$(if ($SourcePath) { " ($SourcePath)" })"
Write-Host "    Components: $($script:SelectedComponents -join ', ')"

Step 'Preparing services'
if ($DryRun) { Warn 'Dry run: service preparation skipped.' } else { Enable-RequiredServices }

# =====================================================================
#  PHASE 1 - DOWNLOAD (nothing is installed here)
# =====================================================================
Step 'Phase 1: downloading packages for this exact build'
$plans = @()

# Provider selection: Windows Update is opt-in only; a local repository beats a download.
if ($SourcePath) {
    $script:LocalRoot = Resolve-LocalSource $SourcePath
}
if ($Source -eq 'Local' -and -not $script:LocalRoot) {
    Fail 'Source "Local" needs -SourcePath pointing at a folder or an .iso that holds the packages.'
    Restore-Services
    Clear-State
    Exit-Script 1
}

foreach ($lang in $Languages) {
    Write-Host "`n  -- $lang ($($Supported[$lang])) --" -ForegroundColor White
    Save-State "Download: $lang"
    $lpInstalled = Test-LanguagePack $lang
    $missingCaps = @(Get-MissingCapabilities $lang -RequiredOnly)
    $allMissing  = @(Get-MissingCapabilities $lang)
    $lxpOk       = (Test-LXP $lang) -or (-not (Test-Component 'SettingsTranslation'))

    if ($lpInstalled -and $missingCaps.Count -eq 0 -and $lxpOk) {
        Ok 'Already fully installed. Nothing to download.'
        $plans += [pscustomobject]@{ Language = $lang; Method = 'None'; Files = @(); Note = 'Already complete' }
        continue
    }

    $plan = $null
    if ($Source -ne 'WindowsUpdate') {
        $files = $null
        if ($script:LocalRoot) {
            $localFiles = @(Find-LocalFiles $lang)
            if ($localFiles.Count -gt 0) {
                Ok "Found $($localFiles.Count) package file(s) for $lang in the local source."
                $files = $localFiles
            } elseif ($Source -eq 'Local') {
                Fail "No package files for $lang were found under $($script:LocalRoot)."
            }
        }
        if (-not $files -and $Source -ne 'Local') {
            try { $files = Find-UupFiles $lang } catch { Fail "Build lookup failed: $($_.Exception.Message)" }
        }

        if ($files) {
            $dir = Join-Path $CacheRoot $lang
            New-Item -Path $dir -ItemType Directory -Force | Out-Null

            # Only what is actually missing: LP, the missing features, and the LXP if not registered
            $neededFods = @($files | Where-Object { $_.Kind -eq 'FOD' } | Where-Object {
                $f = $_
                -not $lpInstalled -or @($allMissing | Where-Object {
                    $short = (($_.Name -split '~')[0] -replace '^Language\.', '') -replace '\.', '-'
                    $f.Name -match "LanguageFeatures-$([regex]::Escape($short))-"
                }).Count -gt 0
            })
            $ordered = @($files | Where-Object { $_.Kind -eq 'LP' -and -not $lpInstalled }) +
                       @($neededFods | Where-Object { $_.Name -match 'Basic' }) +
                       @($neededFods | Where-Object { $_.Name -notmatch 'Basic' }) +
                       @($files | Where-Object { $_.Kind -eq 'LXP' -and -not $lxpOk })

            if ($ordered.Count -eq 0) {
                # Nothing downloadable is missing; typically only the LXP (not part of Windows 11 build sets)
                if (-not $lxpOk -and $Source -eq 'WindowsUpdate') {
                    Ok 'The Settings translation (LXP) will be downloaded from Windows Update.'
                    $plan = [pscustomobject]@{ Language = $lang; Method = 'WindowsUpdate'; Files = @(); Note = 'Settings translation (LXP) via Windows Update' }
                } elseif (-not $lxpOk -and $lpInstalled) {
                    # The Windows 11 package sets carry no LXP. Reporting "no packages available"
                    # made a finished install look broken and re-scheduled the restart resume
                    # forever, so record it as an informational result instead.
                    Warn 'The Settings translation (LXP) is not part of this package set. The display language still installs; add the LXP later if you want translated Settings.'
                    $plan = [pscustomobject]@{ Language = $lang; Method = 'None'; Files = @(); Note = 'Installed; Settings translation (LXP) is not in this package set' }
                } elseif (-not $lxpOk) {
                    Warn 'The Settings translation (LXP) is not part of this package set. The display language still installs; add the LXP later if you want translated Settings.'
                } elseif ($lpInstalled) {
                    $plan = [pscustomobject]@{ Language = $lang; Method = 'None'; Files = @(); Note = 'Installed; the remaining parts have no package in this set' }
                }
            } else {
                $requiredBytes = [int64](($ordered | Measure-Object -Property Size -Sum).Sum)
                $systemDriveName = $env:SystemDrive.TrimEnd(':')
                $driveInfo = Get-PSDrive -Name $systemDriveName -ErrorAction SilentlyContinue
                if ($driveInfo -and $requiredBytes -gt 0 -and $driveInfo.Free -lt ($requiredBytes + 512MB)) {
                    Warn ("Insufficient free space for offline packages: {0:N1} MB required plus 512 MB safety margin; {1:N1} MB available." -f ($requiredBytes / 1MB), ($driveInfo.Free / 1MB))
                    $ordered = @()
                }
            }

            if ($ordered.Count -gt 0 -and $DryRun) {
                $ready = @($ordered | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Kind = $_.Kind; Path = $null; Size = $_.Size } })
                $plan = [pscustomobject]@{ Language = $lang; Method = 'DryRun'; Files = $ready; Note = 'Would download and install' }
            } elseif ($ordered.Count -gt 0) {
                $ready = @()
                $lpMissing = $false
                foreach ($f in $ordered) {
                    $path = if ($f.Path) { Save-LocalFile $f $dir } else { Save-LangFile $f $dir }
                    if ($path) {
                        $ready += [pscustomobject]@{ Name = $f.Name; Kind = $f.Kind; Path = $path; Size = $f.Size }
                    } elseif ($f.Kind -eq 'LP') {
                        $lpMissing = $true
                        break
                    }
                }

                if (-not $lpMissing -and $ready.Count -gt 0) {
                    $note = if ($lpInstalled) { 'Add missing parts' } else { 'Full install' }
                    if (-not $lxpOk -and -not ($ready | Where-Object Kind -eq 'LXP')) {
                        if ($Source -eq 'WindowsUpdate') { $note += ' + LXP via Windows Update' }
                        else { $note += ' (no LXP)' }
                    }
                    $plan = [pscustomobject]@{ Language = $lang; Method = 'Downloaded'; Files = $ready; Note = $note }
                }
            }
        }
    }

    if (-not $plan) {
        if ($Source -eq 'WindowsUpdate') {
            Warn 'Nothing could be prepared offline; Windows Update will download during installation.'
            $plan = [pscustomobject]@{ Language = $lang; Method = 'WindowsUpdate'; Files = @(); Note = 'Download happens at install time' }
        } else {
            Fail "No packages are available for $lang."
            if (-not $SourcePath) {
                Warn 'Add -SourcePath <folder|iso> to use a local repository, or pass -Source WindowsUpdate as a last resort.'
            }
            $plan = [pscustomobject]@{ Language = $lang; Method = 'Failed'; Files = @(); Note = 'No packages available' }
        }
    }
    $plans += $plan
}
Close-LocalSource

# =====================================================================
#  CONFIRMATION
# =====================================================================
Step 'Ready to install'
$plans | ForEach-Object {
    [pscustomobject]@{
        Language = $_.Language
        Method   = $_.Method
        Files    = $_.Files.Count
        'Size MB'= [math]::Round((($_.Files | Measure-Object Size -Sum).Sum) / 1MB, 1)
        Notes    = $_.Note
    }
} | Format-Table -AutoSize | Out-String | Write-Host

Write-Host "    Display language after install: $(if ($keepDisplay) { 'keep current' } else { $DisplayLanguage })"
Write-Host "    Files are stored in: $CacheRoot"
Write-Host "    Logs and work files : $DataRoot"

if ($DryRun) {
    Write-Host ''
    Write-Host "    $(T 'DryRunBanner')" -ForegroundColor Yellow
    Exit-Script 0
}

$work = @($plans | Where-Object { $_.Method -in 'Downloaded', 'WindowsUpdate' })
if ($work.Count -eq 0 -and $keepDisplay) {
    Warn 'Nothing to install.'
    Restore-Services
    Clear-State
    Exit-Script 0
}

if (-not $Yes) {
    Write-Host ''
    if (-not (Read-YesNo (T 'ConfirmInstall'))) {
        Warn 'Installation cancelled. Downloaded files are kept; run the script again to install them.'
        Restore-Services
        Clear-State
        Exit-Script 0
    }
}

# ---------------- pending restart gate ----------------
if ((Test-RebootPending) -or $script:PendingFromPrevious) {
    Step 'Pending restart detected'
    Warn 'Windows has an unfinished installation that needs a restart. Installing now often fails.'
    if ($Resume) {
        Warn 'Already restarted once for this; continuing anyway.'
    } else {
        $restartNow = if ($Yes) { [bool]$Reboot } else { Read-YesNo (T 'ConfirmRestartNow') }
        if ($restartNow) {
            Register-Resume $Languages $DisplayLanguage
            Restore-Services
            Clear-State
            Stop-Transcript | Out-Null
            Write-Host "`nRestarting in 10 seconds..." -ForegroundColor Yellow
            Start-Sleep -Seconds 10
            Restart-Computer -Force
            exit 0
        }
        Warn 'Continuing without restart.'
    }
}

# =====================================================================
#  PHASE 2 - INSTALL
# =====================================================================
Set-CtrlCBlocked $true
Write-Host ''
Write-Host '    Ctrl+C is disabled until the installation finishes.' -ForegroundColor Gray
Write-Host '    If the window is closed anyway, run the script again: it will recover and continue.' -ForegroundColor Gray

$script:StateDirty = $true
Step 'Removing policies that block or auto-remove languages'
$intlPol = 'HKLM:\SOFTWARE\Policies\Microsoft\Control Panel\International'
if (-not (Test-Path $intlPol)) { New-Item -Path $intlPol -Force | Out-Null }
Remove-ItemProperty -Path $intlPol -Name RestrictLanguagePacksAndFeatures -Force -ErrorAction SilentlyContinue
Set-ItemProperty -Path $intlPol -Name BlockCleanupOfUnusedPreinstalledLangPacks -Value 1 -Type DWord
Ok 'Language install allowed; automatic language cleanup blocked.'

$svcPol = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Servicing'
if (-not (Test-Path $svcPol)) { New-Item -Path $svcPol -Force | Out-Null }
Set-ItemProperty -Path $svcPol -Name RepairContentServerSource -Value 2 -Type DWord
Ok 'Servicing may fetch component-store repair content from Windows Update when it needs it.'

Step 'Checking component store'
Save-State 'Component store check'
$health = (Invoke-Dism -Arguments @('/Online', '/Cleanup-Image', '/CheckHealth')).Output -join "`n"
if ($health -match 'not repairable') {
    Fail 'Component store is NOT repairable. Installs will likely fail; an in-place repair is required.'
} elseif ($health -match 'repairable') {
    Warn 'Component store is damaged but repairable.'
    $shouldRepair = $RepairComponentStore -or $script:AutoRepair
    if (-not $shouldRepair -and -not $Yes) {
        $shouldRepair = Read-YesNo (T 'ConfirmRepair')
    }
    if ($shouldRepair) {
        Write-Host '    Running RestoreHealth (can take 10-30 minutes)...'
        Save-State 'Component store repair'
        $repairArgs = @('/Online', '/Cleanup-Image', '/RestoreHealth')
        $repairSourceValid = $true
        if ($RepairSource) {
            $repairSourcePath = $RepairSource -replace '(?i)^wim:', '' -replace '(?i)^esd:', ''
            if ($repairSourcePath -match '^(.+):\d+$') { $repairSourcePath = $Matches[1] }
            if (-not (Test-Path -LiteralPath $repairSourcePath)) { Fail "Repair source not found: $repairSourcePath"; $repairSourceValid = $false }
            else { $repairArgs += "/Source:$RepairSource"; $repairArgs += '/LimitAccess' }
        }
        if ($repairSourceValid -and (Invoke-Dism -Arguments $repairArgs).Ok) { Ok 'Repaired.' }
    } else {
        Warn 'Component-store repair skipped. Use -RepairComponentStore when you are ready to repair it.'
    }
} else {
    Ok 'Healthy.'
}

Step 'Starting installation services'
Start-InstallServices

Step 'Phase 2: installing'
$installIndex = 0
foreach ($p in $work) {
    $installIndex++
    Write-Progress -Activity 'Installing Windows language packages' -Status ("Language {0} of {1}: {2}" -f $installIndex, $work.Count, $p.Language) -PercentComplete ([int](100 * ($installIndex - 1) / [math]::Max(1, $work.Count)))
    $l = $p.Language
    Write-Host "`n  -- $l ($($Supported[$l])) --" -ForegroundColor White
    Save-State "Install: $l"
    if ($p.Method -eq 'Downloaded') {
        $ok = Install-Downloaded $p
        if (-not $ok) {
            Warn 'The offline install did not finish. Windows Update is not used automatically any more: read the error above, then rerun, or pass -Source WindowsUpdate explicitly.'
        } elseif ($ok -and -not (Test-LXP $l) -and $Source -eq 'WindowsUpdate') {
            Write-Host '    Getting the Settings translation (LXP) from Windows Update...'
            $null = Install-ViaWindowsUpdate $l
        }
    } else {
        $null = Install-ViaWindowsUpdate $l
    }
    Update-PackageCache
    Update-CapCache
    switch (Get-LangStatus $l) {
        'Complete' { Ok "${l}: complete." }
        'Partial'  { Warn "${l}: Language Pack installed, some parts still missing (see summary)." }
        default    { Fail "${l}: failed." }
    }
}
Write-Progress -Activity 'Installing Windows language packages' -Completed

Update-PackageCache
Update-CapCache

# ---------------- apply settings ----------------
Step 'Applying language settings'
Save-State 'Applying settings'
$installed = @($Languages | Where-Object { Test-LanguagePack $_ })
try {
    if ($installed.Count -gt 0 -or -not $keepDisplay) {
        $order = @()
        if (-not $keepDisplay -and (Test-LanguagePack $DisplayLanguage)) { $order += $DisplayLanguage }
        $order += $installed | Where-Object { $order -notcontains $_ }
        if ($order.Count -gt 0) {
            $list = New-WinUserLanguageList $order[0]
            foreach ($x in ($order | Select-Object -Skip 1)) { $list.Add($x) }
            foreach ($x in (Get-WinUserLanguageList)) {
                if ($order -notcontains $x.LanguageTag) { $list.Add($x) }
            }
            Set-WinUserLanguageList $list -Force -ErrorAction Stop
            Ok "Input languages: $(($list | ForEach-Object LanguageTag) -join ', ')"
        }
    }

    if (-not $keepDisplay) {
        if (Test-LanguagePack $DisplayLanguage) {
            Set-WinUILanguageOverride -Language $DisplayLanguage -ErrorAction Stop
            if (Get-Command Set-SystemPreferredUILanguage -ErrorAction SilentlyContinue) {
                Set-SystemPreferredUILanguage -Language $DisplayLanguage -ErrorAction Stop
            }
            Set-Culture -CultureInfo $DisplayLanguage -ErrorAction Stop
            Ok "Display language and formats: $DisplayLanguage"

            if (-not $SkipSystemLocale) {
                Set-WinSystemLocale -SystemLocale $DisplayLanguage -ErrorAction Stop
                Ok "System locale (non-Unicode programs): $DisplayLanguage"
            }

            try {
                if (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue) {
                    Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction Stop
                } else {
                    Set-WelcomeScreenLanguage $DisplayLanguage
                }
                Ok 'Copied to Welcome screen, system accounts and new users.'
            } catch {
                Warn "Welcome screen copy failed: $($_.Exception.Message)"
            }
        } else {
            Fail "Display language $DisplayLanguage is not installed; display language left unchanged."
        }
    }
} catch {
    Fail "Applying settings failed: $($_.Exception.Message)"
}

# ---------------- persistence ----------------
Step 'Preventing automatic language removal'
foreach ($t in @(
        @{ Path = '\Microsoft\Windows\MUI\';                         Name = 'LPRemove' },
        @{ Path = '\Microsoft\Windows\LanguageComponentsInstaller\'; Name = 'Uninstallation' })) {
    if (Get-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue) {
        Disable-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue | Out-Null
        Ok "Disabled $($t.Path)$($t.Name)"
    }
}

Set-CtrlCBlocked $false

# ---------------- cleanup ----------------
Restore-Services -PreserveLanguagePolicies

if ($CleanCache -and (Test-Path $CacheRoot)) {
    Remove-Item $CacheRoot -Recurse -Force -ErrorAction SilentlyContinue
    Ok 'Download cache removed.'
}

# ---------------- summary ----------------
Step 'Summary'
$shortName = { param($c) ($c.Name -split '~')[0] -replace '^Language\.', '' }
$Languages | ForEach-Object {
    $lg  = $_
    $req = @(Get-MissingCapabilities $lg -RequiredOnly | ForEach-Object { & $shortName $_ })
    $opt = @(Get-MissingCapabilities $lg | Where-Object { $_.Name -like 'Language.Fonts.*' } | ForEach-Object { & $shortName $_ })
    [pscustomobject]@{
        Language          = $lg
        Status            = Get-LangStatus $lg
        'Settings (LXP)'  = if ($lg -eq 'en-US') { 'built-in' } elseif (-not (Test-Component 'SettingsTranslation')) { 'skipped' } elseif (Test-LXP $lg) { 'OK' } else { 'MISSING' }
        MissingFeatures   = if ($req) { $req -join ', ' } else { '-' }
        'Optional missing'= if ($opt) { $opt -join ', ' } else { '-' }
    }
} | Format-Table -AutoSize | Out-String | Write-Host

$partial = @($Languages | Where-Object {
    # A missing Settings translation (LXP) is never fixed by a restart; counting it here
    # re-registered the resume task at every sign-in without ever finishing.
    (Get-LangStatus $_) -eq 'Partial' -and @(Get-MissingCapabilities $_ -RequiredOnly).Count -gt 0
})
$lxpOnly = @($Languages | Where-Object { (Get-LangStatus $_) -eq 'Partial' -and @(Get-MissingCapabilities $_ -RequiredOnly).Count -eq 0 })
if ($lxpOnly.Count -gt 0) { Warn "The Settings translation (LXP) is not available for $($lxpOnly -join ', '); everything else is installed." }
$resumeRegistered = $false

if ($partial.Count -gt 0) {
    if ($Resume) {
        Fail "Still incomplete after the restart: $($partial -join ', ')"
        Warn "Send the log file for diagnosis: $logFile (and $env:windir\Logs\DISM\dism.log)"
    } else {
        Warn "Some parts usually finish only after a restart: $($partial -join ', ')"
        $wantResume = if ($Yes) { $true } else { Read-YesNo (T 'ConfirmResume') }
        if ($wantResume) { Register-Resume $partial 'Keep'; $resumeRegistered = $true }
    }
}

Clear-State

Write-Host ''
Write-Host (T 'NextSteps')
Write-Host (T 'NextReboot')
if ($resumeRegistered) { Write-Host (T 'NextResume') }
Write-Host (T 'NextUpdate')
Write-Host "    Log: $logFile"

Stop-Transcript | Out-Null

$doReboot = [bool]$Reboot
if (-not $doReboot -and -not $Yes) { $doReboot = Read-YesNo (T 'ConfirmReboot') }
if ($doReboot) {
    Exit-SingleInstance
    Write-Host "`nRebooting in 10 seconds..." -ForegroundColor Yellow
    Start-Sleep -Seconds 10
    Restart-Computer -Force
} else {
    Exit-SingleInstance
    Wait-Exit
}
