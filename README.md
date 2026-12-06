# مثبّت لغات Windows — واجهة رسومية (WinForms)
### Windows Language Installer — Experimental WinForms GUI

[![Platform](https://img.shields.io/badge/platform-Windows%2010%2F11-0078D6)](#)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)](#)
[![.NET](https://img.shields.io/badge/.NET%20Framework-4.x-512BD4)](#)
[![Status](https://img.shields.io/badge/status-experimental-orange)](#)

واجهة رسومية **مستقلة** (WinForms) لـ `Install-WindowsLanguage.ps1` — المحرك الأصلي **لا يُعدَّل إطلاقًا**.  
الواجهة ترفع الصلاحية تلقائيًا، تخفي نوافذ الكونسول، وتشغّل المحرك في عملية منفصلة مع عرض مخرجاته لحظة بلحظة، وتُدير التثبيت/الإزالة، واللغة (عربي/إنجليزي/كلاهما)، والتقدّم، والوقت المتبقي، والسجل.

> A standalone WinForms front-end for `Install-WindowsLanguage.ps1`. The engine is never modified; the GUI wraps it, self-elevates, hides consoles, streams output live, and adds bilingual UI, progress, ETA, and a live log.

---

## ✨ الميزات / Features

- **تثبيت / إزالة** لغات Windows (Install / Uninstall) مع وضعَي تشغيل.
- **رفع صلاحية تلقائي** (UAC) — رسالة فشل باللغة المختارة.
- **ثنائية اللغة** (ar / en / both) مع إعادة فتح نظيفة عند التغيير (بدون تجمّد).
- **شريط تقدّم مرسوم** (نسبة + كلي/متبقي + ETA) مع كشف **«مكتمل جزئيًا»** (حالة صفراء).
- **سجل حي ملوّن** (RichTextBox) مع نسخ/فتح مجلد السجلات.
- **تعلّم توقيتات** (Timings) — يُحفظ فقط عند نجاح كامل (لا من تشغيل فاشل/جزئي).
- **نسخة EXE مستقلة** (C# launcher + أيقونة متعددة الدقة) بلا اعتمادات خارجية.
- **فحص ذاتي** `-SelfTest` (19+ فحصًا) بلا نافذة.

---

## 📋 المتطلبات / Requirements

- Windows 10 / 11
- PowerShell 5.1+
- .NET Framework 4.x (موجود افتراضيًا)
- صلاحيات Administrator (الواجهة تطلبها تلقائيًا)
- (اختياري) .NET SDK/`csc.exe` لإعادة بناء الـ EXE

---

## 🚀 التشغيل / Run

### واجهة رسومية (PowerShell)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1
```

### واجهة رسومية (EXE)
```text
Install-WindowsLanguage.Gui.exe
```
(انقر مزدوجًا — ستظهر نافذة UAC.)

### محرك CLI (الأصلي)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.ps1 -Help
```

### فحص ذاتي (بدون نافذة)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1 -SelfTest -InterfaceLanguage both
# أو / or:
Install-WindowsLanguage.Gui.exe -SelfTest -InterfaceLanguage ar
```
النتيجة المتوقعة: `RESULT: OK` ورمز خروج `0`.

---

## 🏗️ بناء الـ EXE / Build the EXE

```powershell
# 1) الأيقونة (اختياري — once)
powershell -NoProfile -ExecutionPolicy Bypass -File .\Build\Make-Icon.ps1

# 2) الـ EXE
powershell -NoProfile -ExecutionPolicy Bypass -File .\Build\Build-Exe.ps1
```
المخرج: `Install-WindowsLanguage.Gui.exe` (≈218 KB) في جذر المشروع.  
الـ EXE يضمّن السكربتين؛ إن نُقل وحده يستخرجهما إلى `%LOCALAPPDATA%\WindowsLanguageInstaller`.

---

## 📸 لقطات الشاشة / Screenshots

| عربي + English (both) | English only | عربي فقط (ar) |
|---|---|---|
| ![واجهة bilingual](screenshots/gui-both.png) | ![واجهة English](screenshots/gui-en.png) | ![واجهة Arabic](screenshots/gui-ar.png) |

> لقطات ملتقطة من النسخة 0.5.0 (Windows 11). 
> Screenshots captured from v0.5.0 on Windows 11.

## 📁 هيكل المشروع / Structure

```
.
├── Install-WindowsLanguage.ps1          # المحرك الأصلي (غير معدّل)
├── Install-WindowsLanguage.cmd           # مشغّل CLI
├── Install-WindowsLanguage.Gui.ps1      # الواجهة (WinForms)
├── Install-WindowsLanguage.Gui.cmd       # مشغّل الواجهة
├── Install-WindowsLanguage.Tests.ps1     # اختبارات
├── Build/
│   ├── Launcher.cs                      # مشغّل C# (EXE)
│   ├── Make-Icon.ps1                    # توليد الأيقونة
│   └── Build-Exe.ps1                    # ترجمة الـ EXE
├── Install-WindowsLanguage_Data/        # بيانات/سجلات/إعدادات (مستبعدة من git)
└── README.md
```

---

## 🧠 كيف يعمل / How it works

1. الواجهة (`Install-WindowsLanguage.Gui.ps1`) **لا تُعدّل** المحرك؛ تبني وسائط CLI وتشغّل `Install-WindowsLanguage.ps1` في عملية مخفية.
2. المخرج (stdout/stderr) يُقرأ حيًا ويُلوَّن في `RichTextBox`.
3. حالة النتيجة تُقرأ من **سجل التشغيل** (علامات المحرك) لا من رمز الخروج (لأن المحرك يُرجع 0 مع `Partial`).
4. التقدّم/ETA يُحسبان من `PendingTimings` ويُحفظان (`Commit-Timings`) **فقط** при نجاح كامل.
5. كشف `Partial` → حالة صفراء «مكتمل جزئيًا» ولا يبلغ 100%.

---

## ⚙️ إعدادات / Settings

- `Install-WindowsLanguage_Data\State\gui-settings.json` — لغة الواجهة (`ar`/`en`/`both`).
- `Install-WindowsLanguage_Data\Logs\` — سجلات GUI والمحرك.
- `Install-WindowsLanguage_Data\Temp\` — ملفات إجابات/أوامر مؤقتة.

---

## 🛡️ ملاحظات / Notes

- المحرك `Install-WindowsLanguage.ps1` **غير معدَّل** (الواجهة بجانبه فقط).
- بلا sudo/تصعيد؛ رفع الصلاحية عبر UAC من داخل الواجهة.
- شريط التقدّم مرسوم يدويًا (`LangGuiProgressBar`) لتجنّب قطعه.
- تغيير اللغة يعيد فتح التطبيق (لتجنب تجمّد النافذة).

---

## 🤝 المساهمة / Contributing

PRs/Issues مرحب بها. يُرجى تشغيل `-SelfTest` (الثلاث لغات) قبل الإرسال:
```powershell
foreach ($l in 'ar','en','both') {
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1 -SelfTest -InterfaceLanguage $l
}
```

---

## 📜 الترخيص / License

لم يُحدد بعد — أضف ملف `LICENSE` عند اختيارك (MIT/Apache-2.0/...).  
Not specified yet — add a `LICENSE` file of your choice.