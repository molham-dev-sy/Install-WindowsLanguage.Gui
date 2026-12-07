<#
.SYNOPSIS
    واجهة رسومية تجريبية (WinForms) لمثبّت لغات Windows — ثنائية اللغة (عربي / إنجليزي).
    Experimental WinForms front-end for the Windows language installer (bilingual AR/EN).

.DESCRIPTION
    ملف مستقل بجانب النسخة الأصلية؛ لا يعدّل Install-WindowsLanguage.ps1 إطلاقًا.
    المستقل: يرفع الصلاحية تلقائيًا، يخفي نوافذ cmd / PowerShell، ويشغّل المحرك
    كما هو في عملية منفصلة مع عرض مخرجاته لحظة بلحظة.
    Standalone: self-elevates, hides the console windows and runs the unchanged
    engine in a separate process while streaming its output into the log.

    يدعم التثبيت والإزالة (UninstallLanguages) مع عرض ثنائي اللغة في الواجهة.

.PARAMETER SelfTest
    يبني الواجهة ويتحقق من القارئ الحي وبناء الوسائط ووضع الإزالة ثم يخرج بلا نافذة.

.PARAMETER Elevated
    داخلي: يعني أن هذه النسخة رفعت صلاحيتها بالفعل (منع التكرار).

.NOTES
    Version 0.5.0 (experimental)

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1 -SelfTest
#>
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [switch]$Elevated,
    [ValidateSet('ar', 'en', 'both')]
    [string]$InterfaceLanguage = ''
)

$ErrorActionPreference = 'Stop'
$GuiVersion = '0.6.0'

$ScriptDirectory = Split-Path -Parent $PSCommandPath
$EnginePath      = Join-Path $ScriptDirectory 'Install-WindowsLanguage.ps1'
$DataRoot        = Join-Path $ScriptDirectory 'Install-WindowsLanguage_Data'
$LogRoot         = Join-Path $DataRoot 'Logs'
$TempRoot        = Join-Path $DataRoot 'Temp'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
[Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# ---------------------------------------------------------------- إخفاء نافذة الكونسول
# WindowStyle Hidden لا يكفي دائمًا، لذلك نخفي الكونسول من داخل العملية نفسها
# مع إبقاء نافذة WinForms ظاهرة بشكل طبيعي.
$consoleHideSource = @'
using System;
using System.Runtime.InteropServices;
public static class LangGuiConsole {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    public static bool Hide() {
        IntPtr handle = GetConsoleWindow();
        if (handle == IntPtr.Zero) { return false; }
        return ShowWindow(handle, 0);
    }
}
'@
try {
    if (-not ('LangGuiConsole' -as [type])) { Add-Type -TypeDefinition $consoleHideSource -ErrorAction Stop }
} catch { }

# شريط تقدّم مرسوم يدويًا: يحل مشكلة شريط ProgressBar الأصلي العريض/المقطوع،
# ويدعم اتجاه RTL ويعرض النسبة داخله.
$progressBarSource = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class LangGuiProgressBar : Control {
    private double _percent;
    private string _caption = string.Empty;

    public Color TrackColor { get; set; }
    public Color AccentColor { get; set; }

    public LangGuiProgressBar() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        TrackColor = Color.FromArgb(226, 231, 237);
        AccentColor = Color.FromArgb(47, 111, 235);
        Font = new Font("Segoe UI", 8.5f, FontStyle.Bold);
        Height = 22;
    }

    public double Percent {
        get { return _percent; }
        set {
            double v = value;
            if (v < 0) { v = 0; }
            if (v > 100) { v = 100; }
            if (Math.Abs(_percent - v) > 0.001) { _percent = v; Invalidate(); }
        }
    }

    public string Caption {
        get { return _caption; }
        set { _caption = value == null ? string.Empty : value; Invalidate(); }
    }

    private static GraphicsPath Pill(Rectangle r) {
        GraphicsPath p = new GraphicsPath();
        int d = Math.Min(r.Height, r.Width);
        if (d <= 2) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 90, 180);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 180);
        p.CloseFigure();
        return p;
    }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.Half;

        Color back = Parent != null ? Parent.BackColor : BackColor;
        using (SolidBrush b = new SolidBrush(back)) { g.FillRectangle(b, ClientRectangle); }

        int h = Math.Min(22, Height - 4);
        if (h < 6) { h = 6; }
        Rectangle track = new Rectangle(1, (Height - h) / 2, Width - 2, h);
        if (track.Width <= 4) { return; }
        using (GraphicsPath tp = Pill(track)) using (SolidBrush tb = new SolidBrush(TrackColor)) { g.FillPath(tb, tp); }

        double frac = _percent / 100.0;
        int fillWidth = (int)Math.Round(track.Width * frac);
        if (frac > 0 && fillWidth < h) { fillWidth = h; }
        if (fillWidth > track.Width) { fillWidth = track.Width; }
        if (fillWidth > 0) {
            bool rtl = (RightToLeft == RightToLeft.Yes);
            Rectangle fill = new Rectangle(rtl ? track.Right - fillWidth : track.X, track.Y, fillWidth, track.Height);
            using (GraphicsPath fp = Pill(fill)) using (SolidBrush fb = new SolidBrush(AccentColor)) { g.FillPath(fb, fp); }
        }

        string text = string.IsNullOrEmpty(_caption) ? string.Format("{0:N0}%", _percent) : _caption;
        Color textColor = frac >= 0.55 ? Color.White : Color.FromArgb(64, 72, 82);
        TextRenderer.DrawText(g, text, Font, ClientRectangle, textColor,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
    }
}
'@
$script:ProgressTypeReady = $false
try {
    if (-not ('LangGuiProgressBar' -as [type])) {
        Add-Type -TypeDefinition $progressBarSource -ReferencedAssemblies @('System.Drawing', 'System.Windows.Forms') -ErrorAction Stop
    }
    $script:ProgressTypeReady = $true
} catch { $script:ProgressTypeReady = $false }
$script:ConsoleHidden = $false
if (-not $SelfTest) {
    try { $script:ConsoleHidden = [bool][LangGuiConsole]::Hide() } catch { }
}

# لغة الواجهة المحفوظة — تُقرأ مبكرًا لتُستعمل حتى في رسائل ما قبل ظهور النافذة
function Get-SavedUiLanguage {
    try {
        $file = Join-Path (Join-Path $DataRoot 'State') 'gui-settings.json'
        if (-not [IO.File]::Exists($file)) { return 'both' }
        $value = ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json).interfaceLanguage
        if ($value -in @('ar', 'en', 'both')) { return [string]$value }
    } catch { }
    return 'both'
}

function Get-ElevationFailureText([string]$Lang, [string]$Detail) {
    $ar = "تعذّر رفع الصلاحيات تلقائيًا:`n$Detail`n`nاقبل طلب UAC، أو اضغط بزر الفأرة الأيمن على الملف ثم «تشغيل كمسؤول»."
    $en = "Automatic elevation failed:`n$Detail`n`nAccept the UAC prompt, or right-click the file and choose Run as administrator."
    switch ($Lang) {
        'ar' { return $ar }
        'en' { return $en }
        default { return "$ar`n`n$en" }
    }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

# ---------------------------------------------------------------- رفع الصلاحية تلقائيًا
if (-not $isAdmin -and -not $SelfTest -and -not $Elevated) {
    $elevateArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', ('"{0}"' -f $PSCommandPath),
        '-Elevated'
    )
    $started = $false
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ErrorAction Stop -ArgumentList $elevateArgs
        $started = $true
    } catch {
        $lang = Get-SavedUiLanguage
        $msg  = Get-ElevationFailureText $lang $_.Exception.Message
        $title = switch ($lang) { 'ar' { 'مثبّت لغات Windows' } 'en' { 'Windows Language Installer' } default { 'مثبّت لغات Windows · Language Installer' } }
        try { [Windows.Forms.MessageBox]::Show($msg, $title, 'OK', 'Warning') | Out-Null } catch { }
    }
    if ($started -or $true) { exit }
}

# ---------------------------------------------------------------- معلومات البيئة
$engineVersion = 'غير معروف / unknown'
if (Test-Path -LiteralPath $EnginePath) {
    try {
        $m = [regex]::Match([IO.File]::ReadAllText($EnginePath), '(?m)^\$ScriptVersion\s*=\s*''([^'']+)''')
        if ($m.Success) { $engineVersion = $m.Groups[1].Value }
    } catch { }
}

$osName = 'Windows'
$build = ''
try {
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $osName = "$($cv.ProductName)" -replace 'Windows 10', 'Windows 11'
    if ($cv.DisplayVersion) { $osName = "$osName $($cv.DisplayVersion)" }
    $build = "$($cv.CurrentBuild).$($cv.UBR)"
} catch { }

$installedTags = @()
try {
    $installedTags = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\MUI\UILanguages' -ErrorAction Stop |
        ForEach-Object { $_.PSChildName })
} catch { }

$currentDisplayTag = ''
try {
    $override = Get-WinUILanguageOverride -ErrorAction Stop
    if ($override -and $override.Name) { $currentDisplayTag = $override.Name }
} catch { }
if (-not $currentDisplayTag) {
    try { $currentDisplayTag = (Get-WinUserLanguageList -ErrorAction Stop | Select-Object -First 1).LanguageTag } catch { }
}

# ---------------------------------------------------------------- حالة التشغيل
$script:Proc         = $null
$script:Running      = $false
$script:FinishDone   = $false
$script:LiveOutPath  = ''
$script:LiveErrPath  = ''
$script:CodePath     = ''
$script:LauncherPath = ''
$script:AnswersPath  = ''
$script:LiveOffset   = 0
$script:StartTime    = $null
$script:RemoveMode   = $false

# ---------------------------------------------------------------- لغة الواجهة / interface language
# 'both' = العربية + English معًا (الافتراضي) · 'ar' = عربية فقط · 'en' = English only
$script:UiLang       = 'both'
$script:SettingsPath = Join-Path (Join-Path $DataRoot 'State') 'gui-settings.json'

$script:UiStrings = @{
    FormTitle      = @('مثبّت لغات Windows', 'Windows Language Installer')
    LangPick       = @('لغة الواجهة:', 'Interface language:')
    LangAr         = @('عربي فقط', 'Arabic only')
    LangEn         = @('إنجليزي فقط', 'English only')
    LangBoth       = @('عربي + إنجليزي', 'Arabic + English')
    GroupLangs     = @('1) اللغات', '1) Languages')
    Install        = @('تثبيت', 'Install')
    Uninstall      = @('إزالة', 'Uninstall')
    StartInstall   = @('بدء التثبيت', 'Install now')
    StartRemove    = @('بدء الإزالة', 'Uninstall now')
    All            = @('الكل', 'All')
    None           = @('لا شيء', 'None')
    DisplayLbl     = @('لغة العرض:', 'Display language:')
    KeepCurrent    = @('بدون تغيير', 'Keep current')
    GroupSource    = @('2) المصدر', '2) Source')
    SourceAuto     = @('تلقائي — الأسرع', 'Auto (recommended)')
    SourceUup      = @('UUP dump (تنزيل)', 'UUP dump (download)')
    SourceLocal    = @('مجلد / ISO محلي', 'Local folder or ISO')
    Folder         = @('مجلد', 'Folder')
    GroupOpts      = @('3) الخيارات', '3) Options')
    DryRun         = @('فحص فقط (بلا تغييرات)', 'Dry run (no changes)')
    Reboot         = @('إعادة التشغيل عند الانتهاء', 'Restart when done')
    CleanCache     = @('حذف الحزم المخزّنة', 'Delete cached packages')
    GroupComponents = @('4) مكوّنات اللغة', '4) Language components')
    ComponentsNote = @('.esd = ترجمة واجهة Windows (إلزامية). .cab = مكوّنات اختيارية. .appx = ترجمة الإعدادات. إلغاء الاختياري يقلّل الوقت.', '.esd = Windows UI translation (required). .cab = optional features. .appx = Settings translation. Unchecking optional parts saves time.')
    CompDisplay    = @('حزمة العرض — واجهة Windows (.esd) — إلزامية', 'Display pack — Windows UI (.esd) — required')
    CompBasic      = @('لوحة المفاتيح والكتابة (.cab)', 'Keyboard and input (.cab)')
    CompFonts      = @('خطوط إضافية (.cab)', 'Supplemental fonts (.cab)')
    CompLxp        = @('ترجمة الإعدادات — LXP (.appx)', 'Settings translation — LXP (.appx)')
    CompHandwriting = @('الكتابة اليدوية (.cab)', 'Handwriting (.cab)')
    CompOcr        = @('التعرف الضوئي OCR (.cab)', 'Optical character recognition (.cab)')
    CompSpeech     = @('التعرف على الكلام (.cab)', 'Speech recognition (.cab)')
    CompTts        = @('النطق TTS (.cab)', 'Text-to-speech (.cab)')
    PresetRecommended = @('عرض + كتابة (موصى به)', 'Display + input (recommended)')
    PresetFull     = @('كل المكوّنات', 'All components')
    Note           = @('يشغّل المحرك في عملية منفصلة ويعرض مخرجاته لحظة بلحظة.', 'Runs the engine in a separate process with live output.')
    LogGroup       = @('السجل الحي', 'Live log')
    Stop           = @('إيقاف', 'Stop')
    CopyLog        = @('نسخ السجل', 'Copy log')
    LogsFolder     = @('مجلد السجلات', 'Logs folder')
    Close          = @('إغلاق', 'Close')
    Ready          = @('جاهز', 'Ready')
    Elapsed        = @('الزمن:', 'Elapsed:')
    Running        = @('جارٍ التنفيذ…', 'Running…')
    Completed      = @('اكتمل بنجاح', 'Completed')
    PartiallyDone  = @('مكتمل جزئيًا', 'Partially completed')
    FinishedSeeLog = @('انتهى التشغيل — راجع السجل', 'Finished — see log')
    ExitCode       = @('انتهى برمز الخطأ {0}', 'Exit code {0}')
    Selected       = @('المحدد:', 'Selected:')
    Installed      = @('مثبّتة', 'installed')
    BuiltIn        = @('مدمجة', 'built-in')
    ErrorTitle     = @('خطأ', 'Error')
    Copied         = @('نُسخ السجل إلى الحافظة.', 'Log copied to the clipboard.')
    CopyFailed     = @('تعذّر النسخ:', 'Copy failed:')
}

$script:LangNames = @{
    'ar-SA' = @('العربية', 'Arabic')
    'en-US' = @('الإنجليزية', 'English')
    'tr-TR' = @('التركية', 'Turkish')
    'ru-RU' = @('الروسية', 'Russian')
}

# نص جدولي: عربي فقط / إنجليزي فقط / الاثنان معًا
function T([string]$Key) {
    $pair = $script:UiStrings[$Key]
    if (-not $pair) { return $Key }
    $ar = [string]$pair[0]
    $en = [string]$pair[1]
    if ($script:UiLang -eq 'ar') { if ($ar) { return $ar } else { return $en } }
    if ($script:UiLang -eq 'en') { if ($en) { return $en } else { return $ar } }
    if (-not $ar) { return $en }
    if (-not $en -or $ar -eq $en) { return $ar }
    return "$ar · $en"
}

function TJoin([string]$Ar, [string]$En) {
    switch ($script:UiLang) {
        'ar' { return $Ar }
        'en' { return $En }
        default { return "$Ar · $En" }
    }
}

function TMsg([string]$Ar, [string]$En) {
    switch ($script:UiLang) {
        'ar' { return $Ar }
        'en' { return $En }
        default { return "$Ar`n$En" }
    }
}

function Get-LangLabel([string]$Tag) {
    $pair = $script:LangNames[$Tag]
    $ar = if ($pair) { [string]$pair[0] } else { $Tag }
    $en = if ($pair) { [string]$pair[1] } else { $Tag }
    switch ($script:UiLang) {
        'ar' { return "$ar ($Tag)" }
        'en' { return "$en ($Tag)" }
        default { return "$ar — $en ($Tag)" }
    }
}

function Get-GuiSettings {
    if ($SelfTest) { return }
    $script:UiLang = Get-SavedUiLanguage
}

function Save-GuiSettings {
    try {
        $dir = Split-Path -Parent $script:SettingsPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
        $json = @{ interfaceLanguage = $script:UiLang; updated = (Get-Date).ToString('s') } | ConvertTo-Json
        [IO.File]::WriteAllText($script:SettingsPath, $json, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

if ($InterfaceLanguage) { $script:UiLang = $InterfaceLanguage } else { Get-GuiSettings }

$script:Rtl     = ($script:UiLang -ne 'en')
$script:FlowDir = if ($script:Rtl) { [Windows.Forms.FlowDirection]::RightToLeft } else { [Windows.Forms.FlowDirection]::LeftToRight }
# الفاصلة « · » ترمز لازدواج العربية/الإنجليزية، وفي الوضع الواحد نستخدم شرطة
$script:Sep = if ($script:UiLang -eq 'both') { '  · ' } else { '  — ' }

# تغيير اللغة لا يعيد تخطيط النافذة أثناء العمل (كان يسبب تجمدًا):
# نحفظ الاختيار ثم نعيد فتح الواجهة لتُبنى بلغة واحدة نظيفة.
function Restart-Gui {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($isAdmin) { $arguments += '-Elevated' }
    if ($InterfaceLanguage) { $arguments += @('-InterfaceLanguage', $script:UiLang) }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

# ---------------------------------------------------------------- أدوات مساعدة
function New-RowStyle([string]$SizeType, [float]$Value) {
    $style = New-Object Windows.Forms.RowStyle
    $style.SizeType = [Windows.Forms.SizeType]$SizeType
    $style.Height = $Value
    return $style
}

function New-ColumnStyle([string]$SizeType, [float]$Value) {
    $style = New-Object Windows.Forms.ColumnStyle
    $style.SizeType = [Windows.Forms.SizeType]$SizeType
    $style.Width = $Value
    return $style
}

# شكل موحّد للأزرار الثانوية: مسطّح بإطار فاتح وتغيير لون عند المرور
function Set-SecondaryButtonStyle($Button) {
    if (-not $Button) { return }
    $Button.FlatStyle = 'Flat'
    $Button.BackColor = [Drawing.Color]::White
    $Button.ForeColor = [Drawing.Color]::FromArgb(42, 50, 60)
    $Button.FlatAppearance.BorderSize = 1
    $Button.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(199, 206, 215)
    $Button.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(238, 242, 247)
    $Button.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(224, 230, 238)
    $Button.Font = New-Object Drawing.Font('Segoe UI', 9)
}

$script:LogColors = @{
    Text = [Drawing.Color]::FromArgb(214, 218, 222)
    Ok   = [Drawing.Color]::FromArgb(134, 205, 134)
    Warn = [Drawing.Color]::FromArgb(235, 195, 106)
    Err  = [Drawing.Color]::FromArgb(246, 132, 122)
    Step = [Drawing.Color]::FromArgb(112, 180, 240)
    Gui  = [Drawing.Color]::FromArgb(160, 168, 178)
}

function Add-LogText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return }
    $box = $script:LogBox
    if (-not $box) { return }
    if ($box.TextLength -gt 800000) { $box.Clear() }
    $clean = $Text -replace "`r`n", "`n" -replace "`r", "`n"
    $parts = $clean -split "`n"
    $endsWithNewline = $clean.EndsWith("`n")
    for ($i = 0; $i -lt $parts.Count; $i++) {
        $line = $parts[$i]
        $isLast = ($i -eq $parts.Count - 1)
        if ($isLast -and $line -eq '') { break }
        # سطر إجابة التأكيد (Y) الذي يعيده المحرك عند الإزالة لا فائدة من عرضه
        if ($script:RemoveMode -and $line.Trim() -eq 'Y') { continue }
        $color = $script:LogColors.Text
        if ($line -match '^\s*\[OK\]') { $color = $script:LogColors.Ok }
        elseif ($line -match '^\s*\[!\]|^\s*WARNING:') { $color = $script:LogColors.Warn }
        elseif ($line -match '^\s*\[X\]|^\s*\[FATAL\]') { $color = $script:LogColors.Err }
        elseif ($line -match '^\s*==>|^\s*>') { $color = $script:LogColors.Step }
        elseif ($line -match '^\s*\[GUI\]') { $color = $script:LogColors.Gui }
        $box.SelectionStart = $box.TextLength
        $box.SelectionLength = 0
        $box.SelectionColor = $color
        $box.AppendText($line)
        if (-not ($isLast -and -not $endsWithNewline)) { $box.AppendText("`n") }
    }
    $box.SelectionStart = $box.TextLength
    $box.ScrollToCaret()
}

# PowerShell 5.1 يحوّل مخرجاته إلى صفحة الترميز 1252 عند إعادة توجيه stdout،
# فيعود النص العربي مشوّهاً (UTF-8 مقروء كـ CP1252). هنا نعيد فكّه.
$script:Utf8Strict = New-Object Text.UTF8Encoding($false, $true)

function Convert-ConsoleChunk([byte[]]$Bytes) {
    $text = $null
    try { $text = $script:Utf8Strict.GetString($Bytes) } catch { $text = $null }
    if ($null -eq $text) {
        try {
            $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
            return $oem.GetString($Bytes)
        } catch {
            return [Text.Encoding]::UTF8.GetString($Bytes)
        }
    }
    if ($text -match '[^\x00-\x7F]') {
        try {
            $cp1252 = [Text.Encoding]::GetEncoding(1252, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ReplacementFallback)
            $raw = $cp1252.GetBytes($text)
            $fixed = $script:Utf8Strict.GetString($raw)
            if ($fixed -and $fixed -ne $text) { return $fixed }
        } catch { }
    }
    return $text
}

# يقرأ ما أضافه المحرك إلى ملف خرجه منذ آخر قراءة، مع عدم قطع حرف UTF-8 في المنتصف.
function Read-LiveChunk {
    if (-not $script:LiveOutPath -or -not [IO.File]::Exists($script:LiveOutPath)) { return '' }
    try {
        $fs = [IO.File]::Open($script:LiveOutPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    } catch {
        return ''
    }
    try {
        $length = $fs.Length
        if ($length -le $script:LiveOffset) { return '' }
        [void]$fs.Seek($script:LiveOffset, [IO.SeekOrigin]::Begin)
        $count = [int][Math]::Min(65536, $length - $script:LiveOffset)
        $buffer = New-Object byte[] $count
        $read = $fs.Read($buffer, 0, $count)
        if ($read -le 0) { return '' }

        $usable = $read
        $cut = $read - 1
        while ($cut -ge 0 -and ($buffer[$cut] -band 0xC0) -eq 0x80) { $cut-- }
        if ($cut -ge 0) {
            $lead = $buffer[$cut]
            $need = if (($lead -band 0xF8) -eq 0xF0) { 4 }
                    elseif (($lead -band 0xF0) -eq 0xE0) { 3 }
                    elseif (($lead -band 0xE0) -eq 0xC0) { 2 }
                    else { 1 }
            if (($read - $cut) -lt $need) { $usable = $cut }
        }
        if ($usable -le 0) { return '' }
        $script:LiveOffset += $usable
        return Convert-ConsoleChunk ([byte[]]($buffer[0..($usable - 1)]))
    } catch {
        return ''
    } finally {
        $fs.Dispose()
    }
}

function Build-EngineArgumentList {
    param(
        [string[]]$LanguageTags = @(),
        [string]$SourceKind = 'Auto',
        [string]$LocalPath = '',
        [string]$Display = 'Keep',
        [switch]$DryRun,
        [switch]$Reboot,
        [switch]$Remove,
        [switch]$CleanCache,
        [string[]]$Components = @()
    )
    $list = @(
        '-NoProfile'
        '-ExecutionPolicy'; 'Bypass'
        '-File'; ('"{0}"' -f $script:EnginePath)
        '-Languages'; ($LanguageTags -join ',')
        '-Yes'
    )
    if ($Remove) {
        $list += '-UninstallLanguages'
        if ($CleanCache) { $list += '-CleanCache' }
    } else {
        $list += @('-Source', $SourceKind)
        if ($Display -and $Display -ne 'Keep') { $list += @('-DisplayLanguage', $Display) }
        if ($Reboot) { $list += '-Reboot' }
        if ($Components -and $Components.Count -gt 0) { $list += @('-Components', ($Components -join ',')) }
        if ($SourceKind -eq 'Local' -and $LocalPath) { $list += @('-SourcePath', ('"{0}"' -f $LocalPath)) }
    }
    if ($DryRun) { $list += '-DryRun' }
    return $list
}

# المحرك يسأل سؤال تأكيد واحدًا في وضع الإزالة حتى مع -Yes،
# لذلك نجهّز ملف إجابات على المدخل القياسي بدل <nul (الذي قد يجعل السؤال يتكرر).
function Write-AnswersFile([string]$Path) {
    $cmdEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    [IO.File]::WriteAllText($Path, "Y`r`nY`r`n`r`n`r`n", $cmdEncoding)
}

function Write-RunLauncher {
    param(
        [string]$LauncherPath,
        [string]$OutPath,
        [string]$ErrPath,
        [string]$CodePath,
        [string[]]$EngineArguments,
        [string]$InputPath = ''
    )
    $stdin = if ($InputPath) { '< "' + $InputPath + '"' } else { '0<nul' }
    $lines = @(
        '@echo off'
        ('powershell.exe ' + ($EngineArguments -join ' ') + ' 1> "' + $OutPath + '" 2> "' + $ErrPath + '" ' + $stdin)
        'set "RC=%ERRORLEVEL%"'
        ('>"' + $CodePath + '" echo %RC%')
    )
    $cmdEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    [IO.File]::WriteAllText($LauncherPath, ($lines -join "`r`n") + "`r`n", $cmdEncoding)
}

function Update-OperationControls {
    $remove = [bool]$script:RemoveRadio.Checked
    $script:RemoveMode = $remove
    $script:StartBtn.Text = if ($remove) { T 'StartRemove' } else { T 'StartInstall' }
    $script:StartBtn.BackColor = if ($remove) { [Drawing.Color]::FromArgb(160, 54, 42) } else { [Drawing.Color]::FromArgb(31, 122, 70) }

    if (-not $script:Running) {
        $script:DisplayCombo.Enabled = -not $remove
        $script:CleanCacheBox.Enabled = $remove
        if ($script:ComponentGroup) { $script:ComponentGroup.Enabled = -not $remove }
        $script:RebootBox.Enabled = -not $remove
        $script:AutoRadio.Enabled = -not $remove
        $script:UupRadio.Enabled = -not $remove
        $script:LocalRadio.Enabled = -not $remove
        Update-SourceControls
    }

    Update-LanguageLabels

    $suffix = if ($currentDisplayTag) { " ($currentDisplayTag)" } else { '' }
    $script:HintsLabel.Text = if ($remove) {
        TMsg "الإزالة تحذف حزم اللغة المحددة. لا يمكن إزالة لغة العرض الحالية$suffix." "Removal deletes the selected language packs; the current display language cannot be removed$suffix."
    } else {
        TMsg 'التثبيت يضيف حزمة اللغة والمكوّنات المحددة فقط.' 'Installation adds the language pack and only the selected components.'
    }
}

# يوحّد تسميات لغات التثبيت مع وضع الواجهة الحالي (وبدون تعطيلها أثناء التشغيل)
function Update-LanguageLabels {
    foreach ($cb in $script:LangChecks) {
        $tag = [string]$cb.Tag
        $label = Get-LangLabel $tag
        if ($script:RemoveMode -and $tag -eq 'en-US') {
            $label += $script:Sep + (T 'BuiltIn')
            if ($cb.Checked) { $cb.Checked = $false }
            $cb.Enabled = $false
        } else {
            if (-not $script:Running) { $cb.Enabled = $true }
            if ($installedTags -contains $tag) { $label += $script:Sep + (T 'Installed') }
        }
        $cb.Text = $label
    }
}

function Update-SelectionLabel {
    if (-not $script:SelectionLabel) { return }
    $count = 0
    foreach ($cb in $script:LangChecks) { if ($cb.Checked) { $count++ } }
    $script:SelectionLabel.Text = (T 'Selected') + " $count"
}


function Update-SourceControls {
    $enable = $script:LocalRadio.Checked -and -not $script:Running -and -not $script:RemoveMode
    $script:PathBox.Enabled   = $enable
    $script:FolderBtn.Enabled = $enable
    $script:IsoBtn.Enabled    = $enable
}

function Set-Busy([bool]$Busy) {
    $script:Running = $Busy
    foreach ($c in $script:RunControls) {
        try { $c.Enabled = -not $Busy } catch { }
    }
    $script:StartBtn.Enabled = -not $Busy
    $script:StopBtn.Enabled  = $Busy
    if ($Busy) {
        try {
            $script:Progress.AccentColor = [Drawing.Color]::FromArgb(47, 111, 235)
            $script:Progress.Caption = ''
            $script:Progress.Percent = 0
        } catch { }
    } else {
        Update-OperationControls
        Update-SourceControls
    }
}

function Stop-Engine {
    if (-not $script:Proc) { return }
    try { if ($script:Proc.HasExited) { return } } catch { return }
    try { & taskkill.exe /PID $script:Proc.Id /T /F 2>$null | Out-Null } catch { }
}

function Get-RunExitCode {
    if (-not $script:CodePath) { return $null }
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        if (Test-Path -LiteralPath $script:CodePath) {
            $raw = ''
            try { $raw = ([IO.File]::ReadAllText($script:CodePath)).Trim() } catch { }
            if ($raw -match '^-?\d+$') { return [int]$raw }
        }
        Start-Sleep -Milliseconds 60
    }
    return $null
}

# ---------------------------------------------------------------- تقدّم العملية والوقت المتبقي
# المحرك لا يُصدر نسبة مئوية إلى stdout (Write-Progress يذهب إلى مخرجات مضيفه فقط)،
# لذلك تُبنى النسبة من إشارات حقيقية في خرجه: المرحلة، اللغة الحالية، وكل ملف تنزيل
# بحجمه المعلن، مع قياس حجم الملفات فعلياً على القرص أثناء التحميل.
$script:TimingsPath    = Join-Path (Join-Path $DataRoot 'State') 'gui-timings.json'
$script:PackagesRoot   = Join-Path $DataRoot 'Packages'
$script:Timings        = @{}
$script:DefaultTimings = @{ prepare = 20; download = 180; install = 420; remove = 300; finish = 40 }
$script:Plan        = @()
$script:PlanIndex   = 0
$script:StageStart  = $null
$script:RunStart    = $null
$script:StageFrac   = 0
$script:Phase       = ''
$script:CurrentTag  = ''
$script:TagBase     = @{}
$script:TagExpected = @{}
$script:TagGrown       = @{}
$script:LastPercent    = 0
$script:PendingTimings = @()

function Read-Timings {
    if (-not [IO.File]::Exists($script:TimingsPath)) { return }
    try {
        $data = [IO.File]::ReadAllText($script:TimingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $data.PSObject.Properties) {
            $v = 0.0
            if ([double]::TryParse([string]$p.Value, [ref]$v) -and $v -gt 0) { $script:Timings[$p.Name] = $v }
        }
    } catch { }
}

function Save-Timings {
    if ($SelfTest -or $script:Timings.Count -eq 0) { return }
    try {
        $dir = Split-Path -Parent $script:TimingsPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
        [IO.File]::WriteAllText($script:TimingsPath, ($script:Timings | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

function Get-Timing([string]$Key, [bool]$Remove) {
    $mode = if ($Remove) { 'remove' } else { 'install' }
    foreach ($k in @("$mode`:$Key", $Key)) {
        if ($script:Timings.ContainsKey($k)) { return [double]$script:Timings[$k] }
    }
    return [double]$script:DefaultTimings[$Key]
}

# متوسط مرجّح: يجعل تقدير الوقت يقترب من سرعة هذا الجهاز مع كل تشغيل
function Learn-StageTiming([string]$Key, [double]$Seconds, [bool]$Remove) {
    if ($Seconds -le 1) { return }
    $mode = if ($Remove) { 'remove' } else { 'install' }
    $full = "$mode`:$Key"
    $old = if ($script:Timings.ContainsKey($full)) { [double]$script:Timings[$full] } else { 0 }
    $script:Timings[$full] = if ($old -gt 0) { [math]::Round(($old * 2 + $Seconds) / 3, 1) } else { [math]::Round($Seconds, 1) }
}

# التعلّم مسموح فقط عندما ينتهي التشغيل بنجاح كامل (رمز 0 وبلا نتيجة جزئية)،
# لأن مهلات DISM في التشغيلات الفاشلة تُضخّم تقدير زمن التثبيت.
function Test-ShouldLearn($Code, [bool]$Partial) {
    return (($null -ne $Code) -and ([int]$Code -eq 0) -and (-not $Partial))
}

function Commit-Timings {
    if ($script:PendingTimings.Count -eq 0) { return }
    foreach ($item in @($script:PendingTimings)) {
        Learn-StageTiming $item.Key $item.Seconds $item.Remove
    }
    $script:PendingTimings = @()
    Save-Timings
}

function New-RunPlan([string[]]$Languages, [bool]$Remove) {
    $plan = @([pscustomobject]@{ Key = 'prepare'; Tag = ''; Weight = (Get-Timing 'prepare' $Remove) })
    if ($Remove) {
        foreach ($tag in $Languages) { $plan += [pscustomobject]@{ Key = 'remove'; Tag = $tag; Weight = (Get-Timing 'remove' $Remove) } }
    } else {
        foreach ($tag in $Languages) { $plan += [pscustomobject]@{ Key = 'download'; Tag = $tag; Weight = (Get-Timing 'download' $Remove) } }
        foreach ($tag in $Languages) { $plan += [pscustomobject]@{ Key = 'install'; Tag = $tag; Weight = (Get-Timing 'install' $Remove) } }
    }
    $plan += [pscustomobject]@{ Key = 'finish'; Tag = ''; Weight = (Get-Timing 'finish' $Remove) }
    $script:Plan        = $plan
    $script:PlanIndex   = 0
    $script:StageStart  = Get-Date
    $script:RunStart    = Get-Date
    $script:StageFrac   = 0
    $script:Phase       = ''
    $script:CurrentTag  = ''
    $script:TagBase     = @{}
    $script:TagExpected = @{}
    $script:TagGrown       = @{}
    $script:LastPercent    = 0
    $script:PendingTimings = @()
}

function Set-PlanStage([string]$Key, [string]$Tag, [bool]$Remove) {
    $target = -1
    for ($i = 0; $i -lt $script:Plan.Count; $i++) {
        $stage = $script:Plan[$i]
        if ($stage.Key -eq $Key -and (-not $Tag -or $stage.Tag -eq $Tag)) { $target = $i; break }
    }
    if ($target -lt 0 -or $target -lt $script:PlanIndex) { return }
    if ($target -eq $script:PlanIndex -and $script:Plan[$target].Tag -eq $Tag) { return }
    if ($script:StageStart) {
        $script:PendingTimings += [pscustomobject]@{
            Key     = $script:Plan[$script:PlanIndex].Key
            Seconds = ((Get-Date) - $script:StageStart).TotalSeconds
            Remove  = $Remove
        }
    }
    $script:PlanIndex  = $target
    $script:StageStart = Get-Date
    $script:StageFrac  = 0
    if ($Key -eq 'download' -and $Tag) {
        $script:TagBase[$Tag] = Get-FolderBytes $Tag
        if (-not $script:TagExpected.ContainsKey($Tag)) { $script:TagExpected[$Tag] = 0.0 }
    }
}

# حجم ملفات التنزيل الموضوعة فعلاً على القرص لِلغة معيّنة
function Get-FolderBytes([string]$Tag) {
    if (-not $Tag) { return 0 }
    try {
        $dirs = @(Get-ChildItem -LiteralPath $script:PackagesRoot -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue } |
            Where-Object { $_.Name -eq $Tag })
        $bytes = [int64]0
        foreach ($dir in $dirs) {
            foreach ($file in @(Get-ChildItem -LiteralPath $dir.FullName -File -ErrorAction SilentlyContinue)) {
                $bytes += [int64]$file.Length
            }
        }
        return $bytes
    } catch { return 0 }
}

function Update-DownloadFraction {
    if ($script:Phase -ne 'download' -or -not $script:CurrentTag) { return }
    $tag = $script:CurrentTag
    if (-not $script:TagExpected.ContainsKey($tag)) { return }
    $expected = [double]$script:TagExpected[$tag]
    if ($expected -le 0) { return }
    $base = if ($script:TagBase.ContainsKey($tag)) { [double]$script:TagBase[$tag] } else { 0.0 }
    $grown = (Get-FolderBytes $tag) - $base
    if ($script:TagGrown.ContainsKey($tag) -and $grown -lt $script:TagGrown[$tag]) { $grown = [double]$script:TagGrown[$tag] }
    $script:TagGrown[$tag] = $grown
    $frac = $grown / $expected
    if ($frac -gt 1) { $frac = 1 }
    if ($frac -gt $script:StageFrac) { $script:StageFrac = $frac }
}

function Update-RunProgress([string]$Chunk, [bool]$Remove) {
    foreach ($raw in ($Chunk -split "`n")) {
        $line = $raw.Trim()
        if (-not $line) { continue }
        if ($line -match '^==>\s*Phase 1') {
            $script:Phase = 'download'
            Set-PlanStage 'download' '' $Remove
            continue
        }
        if ($line -match '^==>\s*Phase 2') {
            $script:Phase = 'install'
            Set-PlanStage 'install' '' $Remove
            continue
        }
        if ($line -match '^--\s*(\S+)\s*\(') {
            $script:CurrentTag = $Matches[1]
            if ($script:Phase -eq 'download' -or $script:Phase -eq 'install') {
                Set-PlanStage $script:Phase $script:CurrentTag $Remove
            }
            continue
        }
        if ($line -match '^Downloading\s+(.+?)\s+\(([\d.,]+)\s*MB\)') {
            $tag = $script:CurrentTag
            if ($tag) {
                $mb = 0.0
                [void][double]::TryParse(($Matches[2] -replace ',', ''), [ref]$mb)
                if (-not $script:TagExpected.ContainsKey($tag)) { $script:TagExpected[$tag] = 0.0 }
                $script:TagExpected[$tag] = [double]$script:TagExpected[$tag] + ($mb * 1MB)
            }
            continue
        }
        if ($line -match '^==>\s*Removing\s+(\S+)') {
            $script:CurrentTag = $Matches[1]
            $script:Phase = 'remove'
            Set-PlanStage 'remove' $script:CurrentTag $Remove
            continue
        }
        # نهاية تحميل لغة كاملة (حتى لو كانت الملفات موجودة مسبقاً بلا حجم معلن)
        if ($line -match '^\[OK\]\s+(Downloaded and verified|Already downloaded|Already fully installed|Found \d+ package file)') {
            if ($script:Phase -eq 'download') { $script:StageFrac = 1 }
            continue
        }
        if ($line -match '^\[OK\]\s+\S+:\s+complete\.') {
            if ($script:Phase -eq 'install') { $script:StageFrac = 1 }
            continue
        }
        if ($line -match '^==>\s*Preparing') { Set-PlanStage 'prepare' '' $Remove; continue }
        if ($line -match '^==>\s*(Applying language settings|Preventing automatic|Restoring original|Summary)') {
            $script:Phase = 'finish'
            Set-PlanStage 'finish' '' $Remove
            continue
        }
    }
    Update-DownloadFraction
}

function Get-OverallProgress {
    $total = 0.0
    $done = 0.0
    for ($i = 0; $i -lt $script:Plan.Count; $i++) {
        $stage = $script:Plan[$i]
        $weight = [double]$stage.Weight
        if ($weight -le 0) { $weight = 30 }
        $total += $weight
        if ($i -lt $script:PlanIndex) { $done += $weight; continue }
        if ($i -eq $script:PlanIndex) {
            $frac = $script:StageFrac
            if ($stage.Key -in 'prepare', 'install', 'remove', 'finish') {
                $elapsed = if ($script:StageStart) { ((Get-Date) - $script:StageStart).TotalSeconds } else { 0 }
                $frac = [math]::Max($frac, [math]::Min(0.97, [math]::Max(0, $elapsed / $weight)))
            }
            if ($frac -gt 0.99) { $frac = 0.99 }
            $done += $weight * $frac
        }
    }
    $percent = if ($total -gt 0) { 100.0 * $done / $total } else { 0 }
    if ($percent -lt 0) { $percent = 0 }
    if ($percent -gt 99) { $percent = 99 }
    return [pscustomobject]@{ Percent = $percent; Done = $done; Total = $total }
}

function Format-Duration([double]$Seconds) {
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $ts = [TimeSpan]::FromSeconds([math]::Round($Seconds))
    if ($ts.TotalHours -ge 1) { return ('{0:hh\:mm\:ss}' -f $ts) }
    return ('{0:mm\:ss}' -f $ts)
}

function Update-ProgressUi {
    if ($script:Plan.Count -eq 0) { return }
    $p = Get-OverallProgress
    $percent = $p.Percent
    # لا تراجع النسبة للخلف إلا عند اختلاف كبير (تعديل أوزان المرحلة)
    if ($percent -lt $script:LastPercent -and ($script:LastPercent - $percent) -lt 5) { $percent = $script:LastPercent }
    $script:LastPercent = $percent
    try { $script:Progress.Percent = $percent } catch { }

    $elapsed = if ($script:RunStart) { ((Get-Date) - $script:RunStart).TotalSeconds } else { 0 }
    $rate = if ($elapsed -gt 2 -and $p.Done -gt 0.1) { $p.Done / $elapsed } else { 0 }
    $remaining = if ($rate -gt 0) { ($p.Total - $p.Done) / $rate } else { $p.Total - $p.Done }
    $totalEst = if ($rate -gt 0) { $p.Total / $rate } else { $p.Total }

    # النسبة تُعرض داخل شريط التقدّم نفسه، ويبقى هنا الزمن فقط
    $text = (TJoin 'المتبقي' 'Remaining') + ': ' + (Format-Duration $remaining) +
            '  |  ' + (TJoin 'الكلي' 'Total') + ': ' + (Format-Duration $totalEst)

    # أثناء التحميل نعرض أيضاً حجم البايتات الحقيقي
    if ($script:Phase -eq 'download' -and $script:CurrentTag -and $script:TagExpected.ContainsKey($script:CurrentTag)) {
        $expected = [double]$script:TagExpected[$script:CurrentTag]
        $grown = if ($script:TagGrown.ContainsKey($script:CurrentTag)) { [double]$script:TagGrown[$script:CurrentTag] } else { 0 }
        if ($expected -gt 0) {
            $text += '  |  ' + (TJoin 'تنزيل' 'Download') + ': ' + ('{0:N1} / {1:N1} MB' -f ($grown / 1MB), ($expected / 1MB))
        }
    }
    if ($script:EtaLabel) { $script:EtaLabel.Text = $text }
}

Read-Timings

# المحرك يُرجع رمز خروج 0 حتى عندما يبقى جزء من اللغة ناقصاً، لذلك نقرأ علامات
# النتيجة الجزئية من سجل التشغيل نفسه بدل الاعتماد على رمز الخروج وحده.
function Test-RunPartial([string]$Path) {
    if (-not $Path -or -not [IO.File]::Exists($Path)) { return $false }
    try {
        $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
        return [bool]([regex]::IsMatch($text, '(?m)^\s*(?:\[!\]\s+\S+:\s+Language Pack installed, some parts still missing|\S+\s+Partial\b)'))
    } catch { return $false }
}

function Complete-Run {
    if ($script:FinishDone) { return }
    $script:FinishDone = $true
    $script:Timer.Stop()
    $code = Get-RunExitCode
    $elapsed = if ($script:StartTime) { (Get-Date) - $script:StartTime } else { [TimeSpan]::Zero }
    $script:Proc = $null

    if ($script:LiveErrPath -and [IO.File]::Exists($script:LiveErrPath)) {
        $errText = ''
        try { $errText = [IO.File]::ReadAllText($script:LiveErrPath, [Text.Encoding]::UTF8).Trim() } catch { }
        if ($errText) {
            Add-LogText ''
            Add-LogText ('[GUI] ' + (TJoin 'رسائل الخطأ من العملية:' 'Error output from the process:'))
            Add-LogText $errText
        }
    }

    $partial = ($null -ne $code) -and ([int]$code -eq 0) -and (Test-RunPartial $script:LiveOutPath)

    Add-LogText ''
    if ($null -eq $code) {
        Add-LogText ('[GUI] ' + (TMsg 'انتهت العملية، لكن رمز الخروج لم يُقرأ.' 'Process ended, but the exit code could not be read.'))
        $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(96, 104, 112)
        $script:StatusLabel.Text = T 'FinishedSeeLog'
    } elseif ($partial) {
        Add-LogText ('[!] ' + (TMsg 'اكتمل التشغيل جزئيًا: بعض مكوّنات اللغة ما زالت ناقصة (رمز الخروج 0). راجع الملخص في السجل.' 'Run completed partially: some language parts are still missing (exit code 0). See the summary in the log.'))
        $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(180, 120, 0)
        $script:StatusLabel.Text = T 'PartiallyDone'
    } elseif ($code -eq 0) {
        Add-LogText ('[OK] ' + (TMsg 'اكتمل التشغيل بنجاح (رمز الخروج 0).' 'Completed successfully (exit code 0).'))
        $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(28, 122, 60)
        $script:StatusLabel.Text = T 'Completed'
    } else {
        Add-LogText ('[X] ' + (TMsg "انتهى التشغيل برمز الخروج $code. راجع السجل." "Finished with exit code $code. See the log."))
        $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(176, 42, 32)
        $script:StatusLabel.Text = ((T 'ExitCode') -f $code)
    }
    Add-LogText ('    ' + (TJoin 'الزمن الكلي' 'Total time') + ': ' + ('{0:hh\:mm\:ss}' -f $elapsed))
    Add-LogText ('    ' + (TJoin 'سجل هذه الجلسة' 'Session log') + ': ' + $script:LiveOutPath)
    if ($script:RemoveMode) {
        Add-LogText ('[GUI] ' + (TMsg 'قد تحتاج إعادة تشغيل لإكمال الإزالة.' 'A restart may be needed to finish the removal.'))
    }
    $script:ElapsedLabel.Text = (T 'Elapsed') + (' {0:hh\:mm\:ss}' -f $elapsed)
    try {
        if ($partial) {
            $script:Progress.AccentColor = [Drawing.Color]::FromArgb(196, 132, 0)
            $script:Progress.Percent = [math]::Min(99, $script:LastPercent)
        } elseif ($code -eq 0) {
            $script:Progress.AccentColor = [Drawing.Color]::FromArgb(31, 122, 70)
            $script:Progress.Percent = 100
        } elseif ($null -ne $code) {
            $script:Progress.AccentColor = [Drawing.Color]::FromArgb(176, 42, 32)
            $script:Progress.Percent = [math]::Min(99, $script:LastPercent)
        }
    } catch { }
    $script:EtaLabel.Text = (TJoin 'الزمن الكلي' 'Total time') + ': ' + (Format-Duration $elapsed.TotalSeconds)
    if (Test-ShouldLearn $code $partial) { Commit-Timings } else { $script:PendingTimings = @() }
    Set-Busy $false
}

function Start-Engine {
    if ($script:Running) { return }

    $remove = [bool]$script:RemoveRadio.Checked
    $langs = @()
    foreach ($cb in $script:LangChecks) {
        if ($cb.Checked) {
            $tag = [string]$cb.Tag
            if ($remove -and $tag -eq 'en-US') { continue }
            $langs += $tag
        }
    }
    if ($langs.Count -eq 0) {
        [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg 'اختر لغة واحدة على الأقل.' 'Select at least one language.'),
            (TJoin 'لا توجد لغة محددة' 'No language selected'), 'OK', 'Information') | Out-Null
        return
    }
    if (-not (Test-Path -LiteralPath $script:EnginePath)) {
        [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg "لم يُعثر على المحرك:`n$($script:EnginePath)" "Engine not found:`n$($script:EnginePath)"),
            (T 'ErrorTitle'), 'OK', 'Error') | Out-Null
        return
    }
    if (-not $isAdmin) {
        [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg 'هذه العملية تحتاج صلاحية مسؤول. أغلق الواجهة وشغّلها كمسؤول.' 'This operation needs Administrator rights; restart the GUI as administrator.'),
            (TJoin 'صلاحية مطلوبة' 'Elevation required'), 'OK', 'Warning') | Out-Null
        return
    }

    $source = if ($script:UupRadio.Checked) { 'UUP' } elseif ($script:LocalRadio.Checked) { 'Local' } else { 'Auto' }
    $localPath = $script:PathBox.Text.Trim()
    if (-not $remove -and $source -eq 'Local' -and (-not $localPath -or -not (Test-Path -LiteralPath $localPath))) {
        [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg 'اختر مجلدًا أو ملف ISO صالحًا.' 'Choose a valid folder or ISO file.'),
            (TJoin 'مسار غير صالح' 'Invalid path'), 'OK', 'Warning') | Out-Null
        return
    }

    if ($remove) {
        $extra = ''
        if ($currentDisplayTag -and ($langs -contains $currentDisplayTag)) {
            $extra = "`n`n" + (TMsg "[!] $currentDisplayTag هي لغة العرض الحالية ولا يمكن إزالتها الآن." "[!] $currentDisplayTag is the current display language and cannot be removed now.")
        }
        $answer = [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg "سيتم حذف حزم اللغة المحددة:`n$($langs -join ', ')$extra`n`nهل تريد المتابعة؟" "These language packs will be removed:`n$($langs -join ', ')$extra`n`nContinue?"),
            (TJoin 'تأكيد الإزالة' 'Confirm removal'), 'YesNo', 'Warning')
        if ($answer -ne [Windows.Forms.DialogResult]::Yes) { return }
    }

    if (-not $remove -and $script:RebootBox.Checked) {
        $answer = [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg 'سيُعاد تشغيل الكمبيوتر تلقائيًا بعد اكتمال التثبيت. متابعة؟' 'The computer will restart automatically when done. Continue?'),
            (TJoin 'تأكيد إعادة التشغيل' 'Confirm restart'), 'YesNo', 'Warning')
        if ($answer -ne [Windows.Forms.DialogResult]::Yes) { return }
    }

    $display = 'Keep'
    $selected = $script:DisplayCombo.SelectedItem
    if ($selected -and $selected.Tag) { $display = [string]$selected.Tag }

    $components = @('LanguagePack')
    foreach ($key in @('BasicInput','Fonts','SettingsTranslation','Handwriting','OCR','Speech','Tts')) {
        if ($script:ComponentChecks.ContainsKey($key) -and $script:ComponentChecks[$key].Checked) { $components += $key }
    }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    New-Item -Path $LogRoot -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
    New-Item -Path $TempRoot -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
    $script:LiveOutPath  = Join-Path $LogRoot "Gui_$stamp.out.log"
    $script:LiveErrPath  = Join-Path $LogRoot "Gui_$stamp.err.log"
    $script:CodePath     = Join-Path $LogRoot "Gui_$stamp.code.txt"
    $script:LauncherPath = Join-Path $TempRoot "Gui_$stamp.cmd"
    $script:AnswersPath  = Join-Path $TempRoot "Gui_$stamp.answers.txt"

    $script:LiveOffset = 0
    $script:FinishDone = $false

    $argList = Build-EngineArgumentList -LanguageTags $langs -SourceKind $source -LocalPath $localPath `
        -Display $display -DryRun:$script:DryRunBox.Checked -Reboot:($script:RebootBox.Checked -and -not $remove) `
        -Remove:$remove -CleanCache:$script:CleanCacheBox.Checked -Components $components

    $inputPath = ''
    if ($remove) {
        try {
            Write-AnswersFile $script:AnswersPath
            $inputPath = $script:AnswersPath
        } catch {
            Add-LogText ('[GUI] ' + (TMsg "تعذّر تجهيز ملف الإجابات: $($_.Exception.Message)" "Could not prepare the answers file: $($_.Exception.Message)"))
        }
    }

    $script:LogBox.Clear()
    Add-LogText ('==> ' + (TJoin 'بدء إزالة اللغات' 'Starting language removal'))
    Add-LogText ('    ' + (TJoin 'اللغات' 'Languages') + ': ' + ($langs -join ', '))
    if ($remove) {
        Add-LogText ('    ' + (TJoin 'الوضع' 'Mode') + ': ' + (T 'Uninstall') + '   ·   ' + (T 'CleanCache') + ': ' + $script:CleanCacheBox.Checked)
    } else {
        Add-LogText ('    ' + (TJoin 'المصدر' 'Source') + ': ' + $source + '   ·   ' + (T 'DisplayLbl') + ' ' + $display)
        Add-LogText ('    ' + (TJoin 'المكوّنات' 'Components') + ': ' + ($components -join ', '))
    }
    Add-LogText "    > powershell.exe $($argList -join ' ')"
    Add-LogText ''

    # Start-Process لا يوفّر رمز الخروج عند إعادة توجيه المخرجات، لذلك نولّد
    # مُشغّل .cmd صغيرًا: هو من يوجّه المخرجات ويكتب رمز الخروج في ملف.
    try {
        Write-RunLauncher -LauncherPath $script:LauncherPath -OutPath $script:LiveOutPath `
            -ErrPath $script:LiveErrPath -CodePath $script:CodePath -EngineArguments $argList -InputPath $inputPath
        $script:Proc = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', ('"{0}"' -f $script:LauncherPath)) `
            -WindowStyle Hidden -PassThru -ErrorAction Stop
    } catch {
        Add-LogText ('[X] ' + (TMsg "تعذّر بدء العملية: $($_.Exception.Message)" "Could not start the process: $($_.Exception.Message)"))
        $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(176, 42, 32)
        $script:StatusLabel.Text = TJoin 'فشل البدء' 'Failed to start'
        return
    }

    $script:StartTime = Get-Date
    $script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(40, 90, 150)
    $script:StatusLabel.Text = T 'Running'
    $script:ElapsedLabel.Text = (T 'Elapsed') + ' 00:00:00'
    New-RunPlan $langs $remove
    Set-Busy $true
    Update-ProgressUi
    $script:Timer.Start()
}

# ================================================================ بناء الواجهة
$form = New-Object Windows.Forms.Form
$form.Text = T 'FormTitle'
$form.ClientSize = New-Object Drawing.Size(1120, 960)
$form.MinimumSize = New-Object Drawing.Size(1000, 830)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object Drawing.Font('Segoe UI', 9)
$form.RightToLeft = if ($script:Rtl) { [Windows.Forms.RightToLeft]::Yes } else { [Windows.Forms.RightToLeft]::No }
$form.RightToLeftLayout = $script:Rtl
$form.BackColor = [Drawing.Color]::FromArgb(245, 246, 248)
try { $form.Icon = [Drawing.SystemIcons]::Shield } catch { }
$script:Form = $form

$root = New-Object Windows.Forms.TableLayoutPanel
$root.Dock = 'Fill'
$root.ColumnCount = 1
$root.RowCount = 5
$root.Padding = New-Object Windows.Forms.Padding(14)
$root.ColumnStyles.Add((New-ColumnStyle 'Percent' 100)) | Out-Null
$root.RowStyles.Add((New-RowStyle 'Absolute' 62)) | Out-Null
$root.RowStyles.Add((New-RowStyle 'Absolute' 286)) | Out-Null
$root.RowStyles.Add((New-RowStyle 'Absolute' 170)) | Out-Null
$root.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null
$root.RowStyles.Add((New-RowStyle 'Absolute' 112)) | Out-Null

# -------- الترويسة
$header = New-Object Windows.Forms.TableLayoutPanel
$header.Dock = 'Fill'
$header.ColumnCount = 2
$header.RowCount = 2
$header.Margin = New-Object Windows.Forms.Padding(0)
$header.ColumnStyles.Add((New-ColumnStyle 'Percent' 100)) | Out-Null
$header.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$header.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$header.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null

$titleLabel = New-Object Windows.Forms.Label
$titleLabel.Text = T 'FormTitle'
$titleLabel.Font = New-Object Drawing.Font('Segoe UI', 15, [Drawing.FontStyle]::Bold)
$titleLabel.AutoSize = $true
$titleLabel.ForeColor = [Drawing.Color]::FromArgb(32, 38, 45)
$titleLabel.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 2)
$header.Controls.Add($titleLabel, 0, 0)

$subtitleLabel = New-Object Windows.Forms.Label
$adminText = if ($isAdmin) { TJoin 'نعم' 'yes' } else { TJoin 'لا' 'no' }
$subtitleLabel.Text = switch ($script:UiLang) {
    'ar' { "واجهة $GuiVersion  —  المحرك $engineVersion  —  $osName ($build)  —  مسؤول: $adminText" }
    'en' { "GUI $GuiVersion  ·  engine $engineVersion  ·  $osName ($build)  ·  admin: $adminText" }
    default { "واجهة GUI $GuiVersion  ·  المحرك engine $engineVersion  ·  $osName ($build)  ·  مسؤول admin: $adminText" }
}
$subtitleLabel.AutoSize = $true
$subtitleLabel.ForeColor = [Drawing.Color]::FromArgb(105, 112, 120)
$header.Controls.Add($subtitleLabel, 0, 1)

# اختيار لغة الواجهة: عربي فقط / إنجليزي فقط / كلاهما
$uiLangPick = New-Object Windows.Forms.FlowLayoutPanel
$uiLangPick.AutoSize = $true
$uiLangPick.WrapContents = $false
$uiLangPick.FlowDirection = $script:FlowDir
$uiLangPick.Margin = New-Object Windows.Forms.Padding(0)
$uiLangPick.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right

$script:UiLangCombo = New-Object Windows.Forms.ComboBox
$script:UiLangCombo.DropDownStyle = 'DropDownList'
$script:UiLangCombo.Width = 186
$script:UiLangCombo.DisplayMember = 'Text'
$script:UiLangCombo.Margin = New-Object Windows.Forms.Padding(4, 0, 0, 0)
foreach ($entry in @(
        [pscustomobject]@{ Text = (T 'LangAr'); Tag = 'ar' }
        [pscustomobject]@{ Text = (T 'LangEn'); Tag = 'en' }
        [pscustomobject]@{ Text = (T 'LangBoth'); Tag = 'both' }
    )) {
    [void]$script:UiLangCombo.Items.Add($entry)
}
$script:UiLangCombo.SelectedIndex = @('ar', 'en', 'both').IndexOf($script:UiLang)
$uiLangPick.Controls.Add($script:UiLangCombo)

$script:UiLangLabel = New-Object Windows.Forms.Label
$script:UiLangLabel.Text = T 'LangPick'
$script:UiLangLabel.AutoSize = $true
$script:UiLangLabel.ForeColor = [Drawing.Color]::FromArgb(80, 88, 96)
$script:UiLangLabel.Margin = New-Object Windows.Forms.Padding(4, 5, 0, 0)
$uiLangPick.Controls.Add($script:UiLangLabel)

$header.Controls.Add($uiLangPick, 1, 0)
$header.SetRowSpan($uiLangPick, 2)
$root.Controls.Add($header, 0, 0)

# -------- صف الخيارات
$optionsRow = New-Object Windows.Forms.TableLayoutPanel
$optionsRow.Dock = 'Fill'
$optionsRow.ColumnCount = 3
$optionsRow.RowCount = 1
$optionsRow.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 6)
$optionsRow.ColumnStyles.Add((New-ColumnStyle 'Percent' 52)) | Out-Null
$optionsRow.ColumnStyles.Add((New-ColumnStyle 'Percent' 27)) | Out-Null
$optionsRow.ColumnStyles.Add((New-ColumnStyle 'Percent' 21)) | Out-Null
$optionsRow.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

# --- اللغات
$langGroup = New-Object Windows.Forms.GroupBox
$langGroup.Text = T 'GroupLangs'
$langGroup.Dock = 'Fill'
$langGroup.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 6)
$langGroup.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)

$langGrid = New-Object Windows.Forms.TableLayoutPanel
$langGrid.Dock = 'Fill'
$langGrid.ColumnCount = 1
$langGrid.RowCount = 5
$langGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$langGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$langGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$langGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$langGrid.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

# العملية: تثبيت أو إزالة
$operationPanel = New-Object Windows.Forms.FlowLayoutPanel
$operationPanel.AutoSize = $true
$operationPanel.WrapContents = $false
$operationPanel.FlowDirection = $script:FlowDir
$operationPanel.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 4)

$script:InstallRadio = New-Object Windows.Forms.RadioButton
$script:InstallRadio.Text = T 'Install'
$script:InstallRadio.AutoSize = $true
$script:InstallRadio.Checked = $true
$script:InstallRadio.Margin = New-Object Windows.Forms.Padding(6, 2, 6, 2)
$operationPanel.Controls.Add($script:InstallRadio)

$script:RemoveRadio = New-Object Windows.Forms.RadioButton
$script:RemoveRadio.Text = T 'Uninstall'
$script:RemoveRadio.AutoSize = $true
$script:RemoveRadio.Margin = New-Object Windows.Forms.Padding(6, 2, 6, 2)
$operationPanel.Controls.Add($script:RemoveRadio)
$langGrid.Controls.Add($operationPanel, 0, 0)

# اللغات المدعومة
$langPanel = New-Object Windows.Forms.FlowLayoutPanel
$langPanel.AutoSize = $true
$langPanel.WrapContents = $true
$langPanel.FlowDirection = $script:FlowDir
$langPanel.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 2)

$script:LangChecks = @()
foreach ($tag in @('ar-SA', 'en-US', 'tr-TR', 'ru-RU')) {
    $cb = New-Object Windows.Forms.CheckBox
    $cb.Tag = $tag
    $cb.Text = Get-LangLabel $tag
    if ($installedTags -contains $tag) { $cb.Text += $script:Sep + (T 'Installed') }
    $cb.AutoSize = $true
    $cb.Margin = New-Object Windows.Forms.Padding(4, 6, 12, 2)
    $langPanel.Controls.Add($cb)
    $script:LangChecks += $cb
}
$langGrid.Controls.Add($langPanel, 0, 1)

# تحديد الكل / لا شيء
$pickPanel = New-Object Windows.Forms.FlowLayoutPanel
$pickPanel.AutoSize = $true
$pickPanel.WrapContents = $false
$pickPanel.FlowDirection = $script:FlowDir
$pickPanel.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 2)

$script:AllBtn = New-Object Windows.Forms.Button
$script:AllBtn.Text = T 'All'
$script:AllBtn.Size = New-Object Drawing.Size(96, 26)
$script:AllBtn.Margin = New-Object Windows.Forms.Padding(4, 0, 6, 0)
Set-SecondaryButtonStyle $script:AllBtn
$pickPanel.Controls.Add($script:AllBtn)

$script:NoneBtn = New-Object Windows.Forms.Button
$script:NoneBtn.Text = T 'None'
$script:NoneBtn.Size = New-Object Drawing.Size(104, 26)
$script:NoneBtn.Margin = New-Object Windows.Forms.Padding(4, 0, 6, 0)
Set-SecondaryButtonStyle $script:NoneBtn
$pickPanel.Controls.Add($script:NoneBtn)
$langGrid.Controls.Add($pickPanel, 0, 2)

# لغة العرض
$displayPanel = New-Object Windows.Forms.FlowLayoutPanel
$displayPanel.AutoSize = $true
$displayPanel.WrapContents = $false
$displayPanel.FlowDirection = $script:FlowDir
$displayPanel.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 2)

$displayLabel = New-Object Windows.Forms.Label
$displayLabel.Text = T 'DisplayLbl'
$displayLabel.AutoSize = $true
$displayLabel.Margin = New-Object Windows.Forms.Padding(4, 7, 4, 2)
$displayPanel.Controls.Add($displayLabel)

$script:DisplayCombo = New-Object Windows.Forms.ComboBox
$script:DisplayCombo.DropDownStyle = 'DropDownList'
$script:DisplayCombo.Width = 300
$script:DisplayCombo.DisplayMember = 'Text'
$script:DisplayCombo.Margin = New-Object Windows.Forms.Padding(4, 4, 4, 2)
[void]$script:DisplayCombo.Items.Add([pscustomobject]@{ Text = (T 'KeepCurrent'); Tag = 'Keep' })
foreach ($tag in @('ar-SA', 'en-US', 'tr-TR', 'ru-RU')) {
    [void]$script:DisplayCombo.Items.Add([pscustomobject]@{ Text = (Get-LangLabel $tag); Tag = $tag })
}
$script:DisplayCombo.SelectedIndex = 0
$displayPanel.Controls.Add($script:DisplayCombo)
$langGrid.Controls.Add($displayPanel, 0, 3)

$script:HintsLabel = New-Object Windows.Forms.Label
$script:HintsLabel.Text = ''
$script:HintsLabel.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$script:HintsLabel.AutoSize = $true
$script:HintsLabel.MaximumSize = New-Object Drawing.Size(520, 0)
$script:HintsLabel.Margin = New-Object Windows.Forms.Padding(4, 8, 4, 2)
$langGrid.Controls.Add($script:HintsLabel, 0, 4)

$langGroup.Controls.Add($langGrid)
$optionsRow.Controls.Add($langGroup, 0, 0)

# --- المصدر
$sourceGroup = New-Object Windows.Forms.GroupBox
$sourceGroup.Text = T 'GroupSource'
$sourceGroup.Dock = 'Fill'
$sourceGroup.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 6)
$sourceGroup.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)

$sourceGrid = New-Object Windows.Forms.TableLayoutPanel
$sourceGrid.Dock = 'Fill'
$sourceGrid.ColumnCount = 1
$sourceGrid.RowCount = 4
$sourceGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$sourceGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$sourceGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$sourceGrid.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

$script:AutoRadio = New-Object Windows.Forms.RadioButton
$script:AutoRadio.Text = T 'SourceAuto'
$script:AutoRadio.AutoSize = $true
$script:AutoRadio.Checked = $true
$script:AutoRadio.Margin = New-Object Windows.Forms.Padding(4, 6, 4, 2)
$sourceGrid.Controls.Add($script:AutoRadio, 0, 0)

$script:UupRadio = New-Object Windows.Forms.RadioButton
$script:UupRadio.Text = T 'SourceUup'
$script:UupRadio.AutoSize = $true
$script:UupRadio.Margin = New-Object Windows.Forms.Padding(4, 4, 4, 2)
$sourceGrid.Controls.Add($script:UupRadio, 0, 1)

$script:LocalRadio = New-Object Windows.Forms.RadioButton
$script:LocalRadio.Text = T 'SourceLocal'
$script:LocalRadio.AutoSize = $true
$script:LocalRadio.Margin = New-Object Windows.Forms.Padding(4, 4, 4, 2)
$sourceGrid.Controls.Add($script:LocalRadio, 0, 2)

$pathPanel = New-Object Windows.Forms.TableLayoutPanel
$pathPanel.Dock = 'Fill'
$pathPanel.ColumnCount = 3
$pathPanel.RowCount = 1
$pathPanel.Margin = New-Object Windows.Forms.Padding(4, 6, 4, 2)
$pathPanel.ColumnStyles.Add((New-ColumnStyle 'Percent' 100)) | Out-Null
$pathPanel.ColumnStyles.Add((New-ColumnStyle 'Absolute' 74)) | Out-Null
$pathPanel.ColumnStyles.Add((New-ColumnStyle 'Absolute' 54)) | Out-Null

$script:PathBox = New-Object Windows.Forms.TextBox
$script:PathBox.Dock = 'Fill'
$script:PathBox.Margin = New-Object Windows.Forms.Padding(0, 0, 4, 0)
$script:PathBox.Enabled = $false
$pathPanel.Controls.Add($script:PathBox, 0, 0)

$script:FolderBtn = New-Object Windows.Forms.Button
$script:FolderBtn.Text = T 'Folder'
$script:FolderBtn.Dock = 'Fill'
$script:FolderBtn.Enabled = $false
$script:FolderBtn.Margin = New-Object Windows.Forms.Padding(0, 0, 4, 0)
Set-SecondaryButtonStyle $script:FolderBtn
$pathPanel.Controls.Add($script:FolderBtn, 1, 0)

$script:IsoBtn = New-Object Windows.Forms.Button
$script:IsoBtn.Text = 'ISO'
$script:IsoBtn.Dock = 'Fill'
$script:IsoBtn.Enabled = $false
Set-SecondaryButtonStyle $script:IsoBtn
$pathPanel.Controls.Add($script:IsoBtn, 2, 0)

$sourceGrid.Controls.Add($pathPanel, 0, 3)
$sourceGroup.Controls.Add($sourceGrid)
$optionsRow.Controls.Add($sourceGroup, 1, 0)

# --- الخيارات
$optionGroup = New-Object Windows.Forms.GroupBox
$optionGroup.Text = T 'GroupOpts'
$optionGroup.Dock = 'Fill'
$optionGroup.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 6)
$optionGroup.Margin = New-Object Windows.Forms.Padding(0)

$optionGrid = New-Object Windows.Forms.TableLayoutPanel
$optionGrid.Dock = 'Fill'
$optionGrid.ColumnCount = 1
$optionGrid.RowCount = 4
$optionGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$optionGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$optionGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$optionGrid.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

$script:DryRunBox = New-Object Windows.Forms.CheckBox
$script:DryRunBox.Text = T 'DryRun'
$script:DryRunBox.AutoSize = $true
$script:DryRunBox.Margin = New-Object Windows.Forms.Padding(4, 6, 4, 2)
$optionGrid.Controls.Add($script:DryRunBox, 0, 0)

$script:RebootBox = New-Object Windows.Forms.CheckBox
$script:RebootBox.Text = T 'Reboot'
$script:RebootBox.AutoSize = $true
$script:RebootBox.Margin = New-Object Windows.Forms.Padding(4, 4, 4, 2)
$optionGrid.Controls.Add($script:RebootBox, 0, 1)

$script:CleanCacheBox = New-Object Windows.Forms.CheckBox
$script:CleanCacheBox.Text = T 'CleanCache'
$script:CleanCacheBox.AutoSize = $true
$script:CleanCacheBox.Enabled = $false
$script:CleanCacheBox.Margin = New-Object Windows.Forms.Padding(4, 4, 4, 2)
$optionGrid.Controls.Add($script:CleanCacheBox, 0, 2)

$note = New-Object Windows.Forms.Label
$note.Text = T 'Note'
$note.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$note.AutoSize = $true
$note.MaximumSize = New-Object Drawing.Size(230, 0)
$note.Margin = New-Object Windows.Forms.Padding(4, 10, 4, 2)
$optionGrid.Controls.Add($note, 0, 3)

$optionGroup.Controls.Add($optionGrid)
$optionsRow.Controls.Add($optionGroup, 2, 0)
$root.Controls.Add($optionsRow, 0, 1)

# -------- مكوّنات اللغة
$componentGroup = New-Object Windows.Forms.GroupBox
$componentGroup.Text = T 'GroupComponents'
$componentGroup.Dock = 'Fill'
$componentGroup.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 6)
$componentGroup.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 6)
$script:ComponentGroup = $componentGroup

$componentGrid = New-Object Windows.Forms.TableLayoutPanel
$componentGrid.Dock = 'Fill'
$componentGrid.ColumnCount = 2
$componentGrid.RowCount = 3
$componentGrid.ColumnStyles.Add((New-ColumnStyle 'Percent' 100)) | Out-Null
$componentGrid.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$componentGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$componentGrid.RowStyles.Add((New-RowStyle 'AutoSize' 0)) | Out-Null
$componentGrid.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

$componentNote = New-Object Windows.Forms.Label
$componentNote.Text = T 'ComponentsNote'
$componentNote.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$componentNote.AutoSize = $true
$componentNote.MaximumSize = New-Object Drawing.Size(1000, 0)
$componentNote.Margin = New-Object Windows.Forms.Padding(4, 2, 4, 2)
$componentGrid.Controls.Add($componentNote, 0, 0)
$componentGrid.SetColumnSpan($componentNote, 2)

$componentFlow = New-Object Windows.Forms.FlowLayoutPanel
$componentFlow.AutoSize = $true
$componentFlow.WrapContents = $true
$componentFlow.FlowDirection = $script:FlowDir
$componentFlow.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 0)

$script:ComponentChecks = @{}
$script:ComponentTip = New-Object Windows.Forms.ToolTip
$script:ComponentTip.AutoPopDelay = 20000

function Add-ComponentCheck([string]$Key, [string]$LabelKey, [string]$ArTip, [string]$EnTip, [bool]$Checked, [bool]$Required) {
    $cb = New-Object Windows.Forms.CheckBox
    $cb.Tag = $Key
    $cb.Text = T $LabelKey
    $cb.AutoSize = $true
    $cb.Checked = $Checked
    $cb.AutoCheck = -not $Required
    $cb.Enabled = $true
    $cb.Margin = New-Object Windows.Forms.Padding(4, 4, 14, 2)
    $script:ComponentChecks[$Key] = $cb
    $script:ComponentTip.SetToolTip($cb, (TMsg $ArTip $EnTip))
    $componentFlow.Controls.Add($cb)
}

Add-ComponentCheck 'LanguagePack' 'CompDisplay' 'حزمة لغة العرض الأساسية: ترجمة واجهة Windows كلها. إلزامية.' 'Base display language: translates the whole Windows UI. Always required.' $true $true
Add-ComponentCheck 'BasicInput' 'CompBasic' 'لوحة المفاتيح والكتابة والتصحيح التلقائي لهذه اللغة. مطلوبة للكتابة بها.' 'Keyboard layouts, typing and spellcheck for this language. Needed to type in it.' $true $false
Add-ComponentCheck 'Fonts' 'CompFonts' 'خطوط إضافية للنصوص غير اللاتينية (مثل العربية). صغيرة وسريعة.' 'Supplemental fonts for non-Latin scripts such as Arabic. Small and quick.' $true $false
Add-ComponentCheck 'SettingsTranslation' 'CompLxp' 'ترجمة تطبيق الإعدادات والتطبيقات الحديثة (LXP). ليست ضرورية للعرض.' 'Translates Settings and modern apps (LXP). Not required for the display language.' $false $false
Add-ComponentCheck 'Handwriting' 'CompHandwriting' 'التعرف على الكتابة بالقلم أو اللمس. اختيارية وتضيف وقتًا.' 'Pen and touch handwriting recognition. Optional and adds time.' $false $false
Add-ComponentCheck 'OCR' 'CompOcr' 'التعرف الضوئي على النص داخل الصور. اختيارية وتضيف وقتًا.' 'Optical character recognition for text in images. Optional and adds time.' $false $false
Add-ComponentCheck 'Speech' 'CompSpeech' 'التعرف على الكلام باللغة المحددة. اختيارية وتضيف وقتًا.' 'Speech recognition for this language. Optional and adds time.' $false $false
Add-ComponentCheck 'Tts' 'CompTts' 'أصوات النطق لقارئ الشاشة. اختيارية وتضيف وقتًا.' 'Text-to-speech voices for Narrator. Optional and adds time.' $false $false

$componentGrid.Controls.Add($componentFlow, 0, 1)
$componentGrid.SetColumnSpan($componentFlow, 2)

$componentButtons = New-Object Windows.Forms.FlowLayoutPanel
$componentButtons.AutoSize = $true
$componentButtons.WrapContents = $false
$componentButtons.FlowDirection = $script:FlowDir
$componentButtons.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left
$componentButtons.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)

$script:RecommendedBtn = New-Object Windows.Forms.Button
$script:RecommendedBtn.Text = T 'PresetRecommended'
$script:RecommendedBtn.AutoSize = $true
$script:RecommendedBtn.MinimumSize = New-Object Drawing.Size(0, 26)
$script:RecommendedBtn.Margin = New-Object Windows.Forms.Padding(4, 0, 6, 0)
Set-SecondaryButtonStyle $script:RecommendedBtn
$componentButtons.Controls.Add($script:RecommendedBtn)

$script:FullBtn = New-Object Windows.Forms.Button
$script:FullBtn.Text = T 'PresetFull'
$script:FullBtn.AutoSize = $true
$script:FullBtn.MinimumSize = New-Object Drawing.Size(0, 26)
$script:FullBtn.Margin = New-Object Windows.Forms.Padding(4, 0, 6, 0)
Set-SecondaryButtonStyle $script:FullBtn
$componentButtons.Controls.Add($script:FullBtn)

$componentGrid.Controls.Add($componentButtons, 0, 2)
$componentGrid.SetColumnSpan($componentButtons, 2)
$componentGroup.Controls.Add($componentGrid)
$root.Controls.Add($componentGroup, 0, 2)

# -------- السجل الحي
$logGroup = New-Object Windows.Forms.GroupBox
$logGroup.Text = T 'LogGroup'
$logGroup.Dock = 'Fill'
$logGroup.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 8)
$logGroup.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 6)

$script:LogBox = New-Object Windows.Forms.RichTextBox
$script:LogBox.Dock = 'Fill'
$script:LogBox.ReadOnly = $true
$script:LogBox.BackColor = [Drawing.Color]::FromArgb(15, 18, 22)
$script:LogBox.ForeColor = [Drawing.Color]::FromArgb(216, 220, 224)
$script:LogBox.Font = New-Object Drawing.Font('Consolas', 9)
$script:LogBox.WordWrap = $false
$script:LogBox.BorderStyle = 'None'
$script:LogBox.DetectUrls = $false
$script:LogBox.HideSelection = $false
$script:LogBox.RightToLeft = [Windows.Forms.RightToLeft]::No
$script:LogBox.ScrollBars = 'Vertical'
$logGroup.Controls.Add($script:LogBox)
$root.Controls.Add($logGroup, 0, 3)

# -------- الشريط السفلي
$footer = New-Object Windows.Forms.TableLayoutPanel
$footer.Dock = 'Fill'
$footer.ColumnCount = 1
$footer.RowCount = 3
$footer.Margin = New-Object Windows.Forms.Padding(0)
$footer.RowStyles.Add((New-RowStyle 'Absolute' 44)) | Out-Null
$footer.RowStyles.Add((New-RowStyle 'Absolute' 26)) | Out-Null
$footer.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

$buttonBar = New-Object Windows.Forms.FlowLayoutPanel
$buttonBar.Dock = 'Fill'
$buttonBar.FlowDirection = 'LeftToRight'
$buttonBar.WrapContents = $false
$buttonBar.Margin = New-Object Windows.Forms.Padding(0)
$buttonBar.Padding = New-Object Windows.Forms.Padding(0, 2, 0, 0)

$script:StartBtn = New-Object Windows.Forms.Button
$script:StartBtn.Text = T 'StartInstall'
$script:StartBtn.Size = New-Object Drawing.Size(170, 34)
$script:StartBtn.FlatStyle = 'Flat'
$script:StartBtn.FlatAppearance.BorderSize = 0
$script:StartBtn.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(39, 140, 82)
$script:StartBtn.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(25, 101, 58)
$script:StartBtn.BackColor = [Drawing.Color]::FromArgb(31, 122, 70)
$script:StartBtn.ForeColor = [Drawing.Color]::White
$script:StartBtn.Font = New-Object Drawing.Font('Segoe UI', 9.5, [Drawing.FontStyle]::Bold)
$script:StartBtn.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$buttonBar.Controls.Add($script:StartBtn)

$script:StopBtn = New-Object Windows.Forms.Button
$script:StopBtn.Text = T 'Stop'
$script:StopBtn.Size = New-Object Drawing.Size(104, 34)
$script:StopBtn.Enabled = $false
$script:StopBtn.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
Set-SecondaryButtonStyle $script:StopBtn
$buttonBar.Controls.Add($script:StopBtn)

$copyBtn = New-Object Windows.Forms.Button
$copyBtn.Text = T 'CopyLog'
$copyBtn.Size = New-Object Drawing.Size(140, 34)
$copyBtn.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
Set-SecondaryButtonStyle $copyBtn
$buttonBar.Controls.Add($copyBtn)

$logsBtn = New-Object Windows.Forms.Button
$logsBtn.Text = T 'LogsFolder'
$logsBtn.Size = New-Object Drawing.Size(160, 34)
$logsBtn.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
Set-SecondaryButtonStyle $logsBtn
$buttonBar.Controls.Add($logsBtn)

$closeBtn = New-Object Windows.Forms.Button
$closeBtn.Text = T 'Close'
$closeBtn.Size = New-Object Drawing.Size(104, 34)
Set-SecondaryButtonStyle $closeBtn
$buttonBar.Controls.Add($closeBtn)
$footer.Controls.Add($buttonBar, 0, 0)

$statusBar = New-Object Windows.Forms.TableLayoutPanel
$statusBar.Dock = 'Fill'
$statusBar.ColumnCount = 5
$statusBar.RowCount = 1
$statusBar.Margin = New-Object Windows.Forms.Padding(0)
$statusBar.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$statusBar.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$statusBar.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$statusBar.ColumnStyles.Add((New-ColumnStyle 'Percent' 100)) | Out-Null
$statusBar.ColumnStyles.Add((New-ColumnStyle 'AutoSize' 0)) | Out-Null
$statusBar.RowStyles.Add((New-RowStyle 'Percent' 100)) | Out-Null

$script:StatusLabel = New-Object Windows.Forms.Label
$script:StatusLabel.Text = T 'Ready'
$script:StatusLabel.AutoSize = $true
$script:StatusLabel.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
$script:StatusLabel.ForeColor = [Drawing.Color]::FromArgb(60, 68, 76)
$script:StatusLabel.Margin = New-Object Windows.Forms.Padding(0, 3, 18, 0)
$statusBar.Controls.Add($script:StatusLabel, 0, 0)

$script:ElapsedLabel = New-Object Windows.Forms.Label
$script:ElapsedLabel.Text = (T 'Elapsed') + ' 00:00:00'
$script:ElapsedLabel.AutoSize = $true
$script:ElapsedLabel.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$script:ElapsedLabel.Margin = New-Object Windows.Forms.Padding(0, 5, 18, 0)
$statusBar.Controls.Add($script:ElapsedLabel, 1, 0)

$script:SelectionLabel = New-Object Windows.Forms.Label
$script:SelectionLabel.Text = (T 'Selected') + ' 0'
$script:SelectionLabel.AutoSize = $true
$script:SelectionLabel.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$script:SelectionLabel.Margin = New-Object Windows.Forms.Padding(0, 5, 18, 0)
$statusBar.Controls.Add($script:SelectionLabel, 2, 0)

$script:EtaLabel = New-Object Windows.Forms.Label
$script:EtaLabel.Text = (TJoin 'المتبقي' 'Remaining') + ': --:--'
$script:EtaLabel.AutoSize = $true
$script:EtaLabel.ForeColor = [Drawing.Color]::FromArgb(110, 116, 124)
$script:EtaLabel.Margin = New-Object Windows.Forms.Padding(12, 5, 0, 0)
$statusBar.Controls.Add($script:EtaLabel, 4, 0)
$footer.Controls.Add($statusBar, 0, 1)

$script:Progress = New-Object LangGuiProgressBar
$script:Progress.Dock = 'Fill'
$script:Progress.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 4)
$script:Progress.Percent = 0
$footer.Controls.Add($script:Progress, 0, 2)

$root.Controls.Add($footer, 0, 4)
$form.Controls.Add($root)

$script:Timer = New-Object Windows.Forms.Timer
$script:Timer.Interval = 400

$script:RunControls = @($script:LangChecks, $script:UiLangCombo) + @(
    $script:DisplayCombo, $script:AutoRadio, $script:UupRadio, $script:LocalRadio,
    $script:PathBox, $script:FolderBtn, $script:IsoBtn, $script:DryRunBox, $script:RebootBox,
    $script:CleanCacheBox, $script:InstallRadio, $script:RemoveRadio, $script:AllBtn, $script:NoneBtn,
    $script:ComponentGroup)

# ================================================================ الأحداث
$script:StartBtn.Add_Click({ Start-Engine })

$script:StopBtn.Add_Click({
    if (-not $script:Proc) { return }
    try { if ($script:Proc.HasExited) { return } } catch { return }
    $answer = [Windows.Forms.MessageBox]::Show($script:Form,
        (TMsg 'إيقاف التشغيل الآن؟ قد يبقى النظام بحاجة إلى إعادة تشغيل.' 'Stop the current run? A restart may still be needed.'),
        (TJoin 'تأكيد الإيقاف' 'Confirm stop'), 'YesNo', 'Warning')
    if ($answer -eq [Windows.Forms.DialogResult]::Yes) {
        Add-LogText ('[GUI] ' + (TJoin 'إرسال طلب الإيقاف…' 'Sending stop request…'))
        Stop-Engine
    }
})

$copyBtn.Add_Click({
    try {
        [Windows.Forms.Clipboard]::SetText($script:LogBox.Text)
        Add-LogText ('[GUI] ' + (T 'Copied'))
    } catch {
        Add-LogText ('[GUI] ' + (T 'CopyFailed') + ' ' + $_.Exception.Message)
    }
})

$logsBtn.Add_Click({
    if (-not (Test-Path -LiteralPath $LogRoot)) { New-Item -Path $LogRoot -ItemType Directory -Force | Out-Null }
    Start-Process -FilePath 'explorer.exe' -ArgumentList $LogRoot
})

foreach ($cb in $script:LangChecks) { $cb.Add_CheckedChanged({ Update-SelectionLabel }) }

# تغيير اللغة يُحفظ ثم يُعاد فتح الواجهة (إعادة التخطيط أثناء العمل كانت تجمّدها)
$script:UiLangCombo.Add_SelectedIndexChanged({
    $item = $script:UiLangCombo.SelectedItem
    if (-not $item -or -not $item.Tag) { return }
    $tag = [string]$item.Tag
    if ($tag -eq $script:UiLang) { return }
    $previous = $script:UiLang
    $script:UiLang = $tag
    Save-GuiSettings
    if (Restart-Gui) {
        $script:Form.Close()
        return
    }
    $script:UiLang = $previous
    $script:UiLangCombo.SelectedIndex = @('ar', 'en', 'both').IndexOf($previous)
    [Windows.Forms.MessageBox]::Show($script:Form,
        (TMsg 'تعذّر إعادة فتح الواجهة تلقائيًا. أغلق البرنامج وافتحه مرة أخرى لتفعيل اللغة الجديدة.' 'The window could not be reopened automatically. Close and reopen the app to apply the new language.'),
        (T 'ErrorTitle'), 'OK', 'Warning') | Out-Null
})

$closeBtn.Add_Click({ $script:Form.Close() })

$script:AutoRadio.Add_CheckedChanged({ Update-SourceControls })
$script:UupRadio.Add_CheckedChanged({ Update-SourceControls })
$script:LocalRadio.Add_CheckedChanged({ Update-SourceControls })
$script:InstallRadio.Add_CheckedChanged({ Update-OperationControls })
$script:RemoveRadio.Add_CheckedChanged({ Update-OperationControls })

$script:AllBtn.Add_Click({
    foreach ($cb in $script:LangChecks) { if ($cb.Enabled) { $cb.Checked = $true } }
})

$script:NoneBtn.Add_Click({
    foreach ($cb in $script:LangChecks) { $cb.Checked = $false }
})

$script:RecommendedBtn.Add_Click({
    foreach ($key in @('LanguagePack','BasicInput','Fonts')) {
        if ($script:ComponentChecks.ContainsKey($key)) { $script:ComponentChecks[$key].Checked = $true }
    }
    foreach ($key in @('SettingsTranslation','Handwriting','OCR','Speech','Tts')) {
        if ($script:ComponentChecks.ContainsKey($key)) { $script:ComponentChecks[$key].Checked = $false }
    }
})

$script:FullBtn.Add_Click({
    foreach ($cb in $script:ComponentChecks.Values) { if ($cb.Enabled) { $cb.Checked = $true } }
})

$script:FolderBtn.Add_Click({
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = TMsg 'اختر مجلد الحزم' 'Choose the packages folder'
    if ($dialog.ShowDialog($script:Form) -eq [Windows.Forms.DialogResult]::OK) {
        $script:PathBox.Text = $dialog.SelectedPath
        $script:LocalRadio.Checked = $true
    }
    $dialog.Dispose()
})

$script:IsoBtn.Add_Click({
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Title = TMsg 'اختر ملف ISO' 'Choose an ISO file'
    $dialog.Filter = TMsg 'ISO (*.iso)|*.iso|كل الملفات (*.*)|*.*' 'ISO (*.iso)|*.iso|all files (*.*)|*.*'
    if ($dialog.ShowDialog($script:Form) -eq [Windows.Forms.DialogResult]::OK) {
        $script:PathBox.Text = $dialog.FileName
        $script:LocalRadio.Checked = $true
    }
    $dialog.Dispose()
})

$script:Timer.Add_Tick({
    if (-not $script:Running) { return }

    $chunk = Read-LiveChunk
    if ($chunk) {
        Add-LogText $chunk
        Update-RunProgress $chunk $script:RemoveMode
        Update-ProgressUi
        $steps = [regex]::Matches($chunk, '(?m)^==>\s*(.+)$')
        if ($steps.Count -gt 0) {
            $script:StatusLabel.Text = (TJoin 'جارٍ' 'Running') + ': ' + $steps[$steps.Count - 1].Groups[1].Value.Trim()
        }
    }

    if ($script:Proc) {
        $exited = $false
        try { $exited = $script:Proc.HasExited } catch { $exited = $true }
        if ($exited) {
            $tail = Read-LiveChunk
            if ($tail) { Add-LogText $tail }
            Complete-Run
            return
        }
    }

    if ($script:StartTime) {
        $script:ElapsedLabel.Text = (T 'Elapsed') + (' {0:hh\:mm\:ss}' -f ((Get-Date) - $script:StartTime))
    }
})

$form.Add_Shown({
    try {
        $script:Form.Activate()
        $script:Form.BringToFront()
        $script:StartBtn.Focus()
    } catch { }
})

$form.Add_FormClosing({
    param($sender, $e)
    if ($script:Running) {
        $answer = [Windows.Forms.MessageBox]::Show($script:Form,
            (TMsg 'العملية لا تزال تعمل. إيقافها وإغلاق الواجهة الآن؟' 'The run is still active. Stop it and close?'),
            (TJoin 'تأكيد الإغلاق' 'Confirm close'), 'YesNo', 'Warning')
        if ($answer -ne [Windows.Forms.DialogResult]::Yes) {
            $e.Cancel = $true
            return
        }
        Stop-Engine
    }
    $script:Timer.Stop()
})

$form.Add_FormClosed({ $script:Timer.Dispose() })

Update-OperationControls
Update-SelectionLabel

# يجمع نصوص العناصر لعنصر تحكم وما بداخله (يستخدمه الفحص الذاتي)
function Get-TextSnapshot([Windows.Forms.Control]$Root) {
    $texts = @()
    if ($Root.Text) { $texts += $Root.Text }
    foreach ($child in $Root.Controls) { $texts += Get-TextSnapshot $child }
    return $texts
}

# ================================================================ الفحص الذاتي
if ($SelfTest) {
    $probe = Join-Path $env:TEMP ('langgui_selftest_{0}.txt' -f [guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllText($probe, "part1`npart2`n", (New-Object Text.UTF8Encoding($false)))
    $script:LiveOutPath = $probe
    $script:LiveOffset = 0
    $first = Read-LiveChunk
    $second = Read-LiveChunk
    [IO.File]::AppendAllText($probe, "part3`n", (New-Object Text.UTF8Encoding($false)))
    $third = Read-LiveChunk
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue

    $sample = Build-EngineArgumentList -LanguageTags @('ar-SA', 'ru-RU') -SourceKind 'Local' `
        -LocalPath 'D:\ISO\Win11.iso' -Display 'ar-SA' -DryRun -Components @('LanguagePack','BasicInput','Fonts')
    $sampleRemove = Build-EngineArgumentList -LanguageTags @('tr-TR') -Remove -CleanCache -DryRun

    $arabic = -join [char[]](0x0639, 0x0631, 0x0628, 0x064A)
    $arabicBytes = [Text.Encoding]::UTF8.GetBytes($arabic)
    $mojibake = [Text.Encoding]::GetEncoding(1252).GetString($arabicBytes)
    $decodeOk = (Convert-ConsoleChunk $arabicBytes) -eq $arabic
    $repairOk = (Convert-ConsoleChunk ([Text.Encoding]::UTF8.GetBytes($mojibake))) -eq $arabic

    $probeDir = Join-Path $env:TEMP ('langgui_launcher_{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -Path $probeDir -ItemType Directory -Force | Out-Null
    $probeLauncher = Join-Path $probeDir 'run.cmd'
    Write-RunLauncher -LauncherPath $probeLauncher -OutPath 'C:\x\out.log' -ErrPath 'C:\x\err.log' `
        -CodePath 'C:\x\code.txt' -EngineArguments $sampleRemove -InputPath 'C:\x\answers.txt'
    $launcherText = [IO.File]::ReadAllText($probeLauncher)
    $launcherOk = $launcherText.Contains('< "C:\x\answers.txt"') -and $launcherText.Contains('%RC%') -and
                  $launcherText.Contains('echo %RC%') -and $launcherText.Contains('-UninstallLanguages')

    $answersPath = Join-Path $probeDir 'answers.txt'
    Write-AnswersFile $answersPath
    $answersOk = ([IO.File]::ReadAllText($answersPath)).StartsWith('Y')
    Remove-Item -LiteralPath $probeDir -Recurse -Force -ErrorAction SilentlyContinue

    # كل نص في الواجهة يتبع اللغة المختارة وحدها (لا خلط ولا فاصل ثنائي اللغة)
    $snapshot = @(Get-TextSnapshot $form)
    $uiModeOk = switch ($script:UiLang) {
        'en' { @($snapshot | Where-Object { $_ -match '[\u0600-\u06FF]' }).Count -eq 0 }
        'ar' { @($snapshot | Where-Object { $_.Contains(' · ') }).Count -eq 0 }
        default { ($form.Text -match 'Language Installer') -and ($form.Text -match '[\u0600-\u06FF]') }
    }

    # كل قيمة إنجليزية خالية من العربية، وكل قيمة عربية بلا فاصل « · »
    $savedLang = $script:UiLang
    $enUnitOk = @($script:UiStrings.GetEnumerator() | Where-Object { $_.Value[1] -match '[\u0600-\u06FF]' }).Count -eq 0
    $script:UiLang = 'en'
    $enUnitOk = $enUnitOk -and ((T 'GroupLangs') -eq '1) Languages') -and
                ((Get-LangLabel 'ar-SA') -eq 'Arabic (ar-SA)') -and ((TMsg 'أ' 'b') -eq 'b') -and ((TJoin 'أ' 'b') -eq 'b')
    $script:UiLang = 'ar'
    $arUnitOk = ((T 'GroupLangs') -eq '1) اللغات') -and ((Get-LangLabel 'ar-SA') -eq 'العربية (ar-SA)') -and
                ((TMsg 'أ' 'b') -eq 'أ') -and ((TJoin 'أ' 'b') -eq 'أ')
    $script:UiLang = 'both'
    $bothUnitOk = ((T 'Install') -eq 'تثبيت · Install') -and ($script:UiLangCombo.Items.Count -eq 3)
    $script:UiLang = $savedLang

    # تبديل وضع الإزالة يغيّر الزر ويعطّل ما لا يلزم
    $script:RemoveRadio.Checked = $true
    Update-OperationControls
    $removeUiOk = $script:RemoveMode -and $script:CleanCacheBox.Enabled -and
                  (-not $script:DisplayCombo.Enabled) -and (-not $script:LangChecks[1].Enabled)
    $script:InstallRadio.Checked = $true
    Update-OperationControls
    $installUiOk = (-not $script:RemoveMode) -and $script:DisplayCombo.Enabled -and $script:LangChecks[1].Enabled

    # توصيل المسار الحقيقي من الزر إلى القراءة الحية ورمز الخروج، بمحرك وهمي سريع.
    $wiringOk = $false
    $wiringStatus = ''
    $stubDir = Join-Path $env:TEMP ('langgui_wiring_{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -Path $stubDir -ItemType Directory -Force | Out-Null
    $stub = Join-Path $stubDir 'stub.ps1'
    $stubBody = @'
param([string[]]$Languages, [string]$DisplayLanguage, [string]$Source, [string]$SourcePath, [switch]$Yes, [switch]$DryRun, [switch]$Reboot, [string]$Components)
Write-Host "==> stub start"
Start-Sleep -Milliseconds 200
Write-Host "[OK] stub output"
exit 3
'@
    [IO.File]::WriteAllText($stub, $stubBody, [Text.Encoding]::ASCII)

    $savedEngine   = $script:EnginePath
    $savedLogRoot  = $LogRoot
    $savedTempRoot = $TempRoot
    $script:EnginePath = $stub
    $LogRoot  = Join-Path $stubDir 'Logs'
    $TempRoot = Join-Path $stubDir 'Temp'
    $savedAdmin = $isAdmin
    $isAdmin = $true
    $script:LangChecks[0].Checked = $true
    $script:LogBox.Clear()
    Start-Engine
    $deadline = (Get-Date).AddSeconds(25)
    while ($script:Running -and (Get-Date) -lt $deadline) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 80
    }
    $wiringStatus = $script:StatusLabel.Text
    $wiringOk = (-not $script:Running) -and ($wiringStatus -match '3') -and ($script:LogBox.Text -match '\[OK\] stub output')
    $script:EnginePath = $savedEngine
    $LogRoot  = $savedLogRoot
    $TempRoot = $savedTempRoot
    $isAdmin = $savedAdmin
    $script:LangChecks[0].Checked = $false
    $script:LogBox.Clear()
    Remove-Item -LiteralPath $stubDir -Recurse -Force -ErrorAction SilentlyContinue

    # رسالة فشل رفع الصلاحية تتبع اللغة المحفوظة وحدها
    $elevOk = ((Get-ElevationFailureText 'en' 'x') -notmatch '[\u0600-\u06FF]') -and
              ((Get-ElevationFailureText 'ar' 'x') -notmatch 'Automatic elevation failed') -and
              ((Get-ElevationFailureText 'both' 'x') -match '[\u0600-\u06FF]') -and
              ((Get-ElevationFailureText 'both' 'x') -match 'Automatic elevation failed') -and
              ((Get-SavedUiLanguage) -in @('ar', 'en', 'both'))

    # النسبة والوقت المتبقي: إشارات المحرك تسير بالمراحل واللغات، والنسبة ترتفع للأمام
    New-RunPlan @('ar-SA', 'tr-TR') $false
    $script:RunStart = (Get-Date).AddSeconds(-90)
    Update-RunProgress '==> Preparing services' $false
    $p0 = (Get-OverallProgress).Percent
    Update-RunProgress "==> Phase 1: downloading packages for this exact build`n  -- ar-SA (Arabic) --`n    Downloading pack.esd (100 MB)..." $false
    $p1 = (Get-OverallProgress).Percent
    Update-RunProgress "==> Phase 2: installing`n  -- tr-TR (Turkish) --" $false
    $p2 = (Get-OverallProgress).Percent
    Update-ProgressUi
    $progressOk = ($p1 -gt $p0) -and ($p2 -gt $p1) -and
                  ((Format-Duration 3661) -eq '01:01:01') -and ((Format-Duration 95) -eq '01:35') -and
                  ($script:Progress.Percent -ge 0) -and ($script:Progress.Percent -le 100) -and
                  ($script:Progress.Percent -gt 0) -and ($script:EtaLabel.Text -match '\d\d:\d\d') -and
                  ($script:TagExpected['ar-SA'] -gt 0)

    # سير مراحل الإزالة كما في سجل حقيقي (نفس صياغة المحرك)
    New-RunPlan @('tr-TR', 'ru-RU') $true
    $script:RunStart = (Get-Date).AddSeconds(-30)
    Update-RunProgress '==> Preparing Windows servicing for package removal' $true
    $r0 = (Get-OverallProgress).Percent
    Update-RunProgress '==> Removing tr-TR (Turkish)' $true
    $r1 = (Get-OverallProgress).Percent
    Update-RunProgress '==> Removing ru-RU (Russian)' $true
    $r2 = (Get-OverallProgress).Percent
    Update-RunProgress '==> Restoring original services, policies, and scheduled-task states' $true
    $r3 = (Get-OverallProgress).Percent
    $removeProgressOk = ($r1 -gt $r0) -and ($r2 -gt $r1) -and ($r3 -gt $r2) -and
                        ($script:PlanIndex -eq ($script:Plan.Count - 1))

    # نسبة التحميل الحقيقية: حجم الملف المكتوب على القرص ÷ الحجم المعلن
    $savedRoot = $script:PackagesRoot
    $fakeRoot = Join-Path $env:TEMP ('langgui_pkgs_{0}' -f [guid]::NewGuid().ToString('N'))
    $fakeTagDir = Join-Path $fakeRoot 'build1\ar-SA'
    New-Item -Path $fakeTagDir -ItemType Directory -Force | Out-Null
    $script:PackagesRoot = $fakeRoot
    New-RunPlan @('ar-SA') $false
    Update-RunProgress "==> Phase 1: downloading packages for this exact build`n  -- ar-SA (Arabic) --`n    Downloading pack.esd (10 MB)..." $false
    [IO.File]::WriteAllBytes((Join-Path $fakeTagDir 'pack.esd'), (New-Object byte[] 1048576))
    Update-DownloadFraction
    $dlOk = [math]::Abs($script:StageFrac - 0.1) -lt 0.02
    $script:PackagesRoot = $savedRoot
    Remove-Item -LiteralPath $fakeRoot -Recurse -Force -ErrorAction SilentlyContinue

    # كشف النتيجة الجزئية من نص المحرك الحقيقي (رمز الخروج 0 مع Partial)
    $partialDir = Join-Path $env:TEMP ('langgui_partial_{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -Path $partialDir -ItemType Directory -Force | Out-Null
    $partialLog = Join-Path $partialDir 'partial.out.log'
    $cleanLog   = Join-Path $partialDir 'clean.out.log'
    [IO.File]::WriteAllText($partialLog,
        "==> Summary`n`nLanguage Status  Settings (LXP) MissingFeatures Optional missing`n" +
        "-------- ------  -------------- --------------- ----------------`n" +
        "ru-RU    Partial MISSING        -               -              `n`n" +
        "    [!]  The Settings translation (LXP) is not available for ru-RU; everything else is installed.`n",
        (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText($cleanLog,
        "  -- ar-SA (Arabic) --`n    [OK] ar-SA: complete.`n",
        (New-Object Text.UTF8Encoding($false)))
    $partialOk = (Test-RunPartial $partialLog) -and (-not (Test-RunPartial $cleanLog)) -and (-not (Test-RunPartial ''))
    Remove-Item -LiteralPath $partialDir -Recurse -Force -ErrorAction SilentlyContinue

    # أوزان التوقيتات لا تُتعلَّم من تشغيل فاشل أو جزئي
    $timingGateOk = (-not (Test-ShouldLearn 0 $true)) -and (-not (Test-ShouldLearn 3 $false)) -and
                    (-not (Test-ShouldLearn $null $false)) -and (Test-ShouldLearn 0 $false)

    $componentsOk = ($sample -contains '-Components') -and
                    (($sample -join ' ') -match 'LanguagePack,BasicInput,Fonts') -and
                    $script:ComponentChecks['LanguagePack'].Checked -and
                    (-not $script:ComponentChecks['LanguagePack'].AutoCheck) -and
                    $script:ComponentChecks['BasicInput'].Checked -and
                    $script:ComponentChecks['Fonts'].Checked -and
                    (-not $script:ComponentChecks['Handwriting'].Checked) -and
                    (-not $script:ComponentChecks['SettingsTranslation'].Checked)

    $ok = ($form.Controls.Count -eq 1) -and
          ($script:LangChecks.Count -eq 4) -and
          ($script:LogBox -is [Windows.Forms.RichTextBox]) -and
          ($script:StartBtn -is [Windows.Forms.Button]) -and
          ($first -eq "part1`npart2`n") -and ($second -eq '') -and ($third -eq "part3`n") -and
          $decodeOk -and $repairOk -and $launcherOk -and $answersOk -and $wiringOk -and
          $uiModeOk -and $enUnitOk -and $arUnitOk -and $bothUnitOk -and $removeUiOk -and $installUiOk -and
          $elevOk -and $progressOk -and $dlOk -and $removeProgressOk -and $partialOk -and $timingGateOk -and $componentsOk

    Write-Host 'GUI SELF-TEST'
    Write-Host "  form controls : $($form.Controls.Count)"
    Write-Host "  languages     : $($script:LangChecks.Count)"
    Write-Host "  log box       : $($script:LogBox.GetType().Name)"
    Write-Host "  reader chunks : [$first][$second][$third]"
    Write-Host "  decode utf8   : $decodeOk"
    Write-Host "  repair cp1252 : $repairOk"
    Write-Host "  launcher      : $launcherOk"
    Write-Host "  answers file  : $answersOk"
    Write-Host "  ui language   : $script:UiLang"
    Write-Host "  ui mode texts : $uiModeOk"
    Write-Host "  ui lang en    : $enUnitOk"
    Write-Host "  ui lang ar    : $arUnitOk"
    Write-Host "  ui lang both  : $bothUnitOk"
    Write-Host "  remove mode   : $removeUiOk"
    Write-Host "  install mode  : $installUiOk"
    Write-Host "  wiring run    : $wiringOk"
    Write-Host "  elev message  : $elevOk"
    Write-Host "  progress est  : $progressOk"
    Write-Host "  download frac : $dlOk"
    Write-Host "  remove stages : $removeProgressOk"
    Write-Host "  partial state : $partialOk"
    Write-Host "  timing gate   : $timingGateOk"
    Write-Host "  components    : $componentsOk"
    Write-Host "  install args  : $($sample -join ' ')"
    Write-Host "  remove args   : $($sampleRemove -join ' ')"
    $form.Dispose()
    if ($ok) { Write-Host 'RESULT: OK'; exit 0 } else { Write-Host 'RESULT: FAILED'; exit 1 }
}

[void]$form.ShowDialog()
$form.Dispose()
