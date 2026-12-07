# مثبّت لغات Windows — واجهة رسومية (WinForms)
### Windows Language Installer — Experimental WinForms GUI

[![Platform](https://img.shields.io/badge/platform-Windows%2010%2F11-0078D6)](#)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)](#)
[![.NET](https://img.shields.io/badge/.NET%20Framework-4.x-512BD4)](#)

واجهة رسومية **مستقلة** (WinForms) لـ `Install-WindowsLanguage.ps1`.  
المحرك الأصلي لا يُعدَّل — الواجهة تغلّفه، ترفع الصلاحية تلقائيًا، تخفي نوافذ الكونسول، وتشغّله في عملية منفصلة مع عرض مخرجاته لحظة بلحظة.

> A standalone WinForms front-end for `Install-WindowsLanguage.ps1`. The engine is untouched; the GUI wraps it, self-elevates, hides consoles, and streams live output.

---

## ✨ الميزات / Features

- تثبيت / إزالة لغات Windows (Install / Uninstall).
- اختيار مكوّنات اللغة قبل التثبيت: العرض، الكتابة، الخطوط، الإعدادات، اليدوي، OCR، الكلام، النطق — لتقليل مدة التنزيل والتثبيت.
- رفع صلاحية تلقائي (UAC) مع رسالة فشل بلغة الواجهة.
- واجهة ثنائية اللغة: عربي / إنجليزي / كلاهما، مع إعادة فتح نظيفة عند التغيير.
- شريط تقدّم (نسبة + كلي/متبقي + ETA) وكشف حالة «مكتمل جزئيًا».
- سجل حي ملوّن (نسخ / فتح مجلد السجلات).
- نسخة EXE مستقلة (ملف واحد + أيقونة متعددة الدقة) بلا اعتمادات خارجية.
- فحص ذاتي `-SelfTest` (بلا نافذة) للتحقق من بناء الواجهة.

---

## 🧩 مكوّنات الحزم / Package components

| المكوّن | الملف | الوظيفة | مطلوب؟ |
|---|---|---|---|
| حزمة العرض (Display) | `.esd` | ترجمة واجهة Windows: القوائم، الإعدادات، مستكشف الملفات، الحوارات | **نعم** |
| لوحة المفاتيح (Basic) | `.cab` | تخطيطات لوحة المفاتيح والكتابة والتصحيح التلقائي | موصى به |
| الخطوط (Fonts) | `.cab` | خطوط إضافية للنصوص غير اللاتينية (مثل العربية) | موصى به |
| ترجمة الإعدادات (LXP) | `.appx` | ترجمة تطبيق الإعدادات والتطبيقات الحديثة | اختياري |
| الكتابة اليدوية (Handwriting) | `.cab` | التعرف على الكتابة بالقلم أو اللمس | اختياري |
| التعرف الضوئي (OCR) | `.cab` | استخراج النص من الصور | اختياري |
| التعرف على الكلام (Speech) | `.cab` | تحويل الكلام إلى نص | اختياري |
| النطق (TTS) | `.cab` | أصوات قارئ الشاشة | اختياري |

> الافتراضي في الواجهة: **العرض + الكتابة + الخطوط**. هذا يكفي لتغيير لغة العرض والكتابة بها، ويلغي المكوّنات الثقيلة التي تضيف وقتًا بلا فائدة لمعظم المستخدمين.  
> استخدم «كل المكوّنات» عند الحاجة إلى الميزات الاختيارية.

---

## 📋 المتطلبات / Requirements

- Windows 10 / 11
- PowerShell 5.1+
- .NET Framework 4.x (موجود افتراضيًا)
- صلاحيات Administrator (الواجهة تطلبها تلقائيًا)
- (اختياري) `csc.exe` (.NET 4) لإعادة بناء الـ EXE

---

## 🚀 التشغيل / Run

**واجهة رسومية (PowerShell)**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1
```

**واجهة رسومية (EXE)**
```text
Install-WindowsLanguage.Gui.exe   # نقر مزدوج — ستظهر نافذة UAC
```

**محرك CLI (الأصلي)**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.ps1 -Help
```

**فحص ذاتي (بدون نافذة)**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1 -SelfTest -InterfaceLanguage both
```
النتيجة المتوقعة: `RESULT: OK` ورمز خروج `0`.

---

## 🏗️ بناء الـ EXE / Build the EXE

```powershell
# الأيقونة (مرة واحدة)
powershell -NoProfile -ExecutionPolicy Bypass -File .\Build\Make-Icon.ps1

# الـ EXE
powershell -NoProfile -ExecutionPolicy Bypass -File .\Build\Build-Exe.ps1
```
المخرج: `Install-WindowsLanguage.Gui.exe` (≈218 KB) في جذر المشروع.  
إن نُقل الـ EXE وحده، يستخرج السكربتين إلى `%LOCALAPPDATA%\WindowsLanguageInstaller`.

---

## 📸 لقطات الشاشة / Screenshots

| عربي + English | English only | عربي فقط |
|---|---|---|
| ![both](screenshots/gui-both.png) | ![en](screenshots/gui-en.png) | ![ar](screenshots/gui-ar.png) |

---

## 📁 هيكل المشروع / Structure

```
.
├── Install-WindowsLanguage.ps1          # المحرك الأصلي (غير معدّل)
├── Install-WindowsLanguage.cmd
├── Install-WindowsLanguage.Gui.ps1      # الواجهة (WinForms)
├── Install-WindowsLanguage.Gui.cmd
├── Install-WindowsLanguage.Tests.ps1
├── Build/
│   ├── Launcher.cs                      # مشغّل C# (EXE)
│   ├── Make-Icon.ps1                    # توليد الأيقونة
│   └── Build-Exe.ps1                    # ترجمة الـ EXE
├── screenshots/                         # لقطات الواجهة
└── README.md
```

البيانات والسجلات (مستبعدة من git):
- `Install-WindowsLanguage_Data\State\gui-settings.json` — لغة الواجهة.
- `Install-WindowsLanguage_Data\Logs\` — سجلات GUI والمحرك.
- `Install-WindowsLanguage_Data\Temp\` — ملفات مؤقتة.

---

## 🧠 كيف يعمل / How it works

1. الواجهة **لا تُعدّل** المحرك؛ تبني وسائط CLI وتشغّله في عملية منفصلة.
2. المخرج (stdout/stderr) يُقرأ حيًا ويُلوَّن في السجل.
3. حالة النتيجة تُقرأ من سجل التشغيل (لأن المحرك يُرجع 0 مع `Partial`).
4. التقدّم/ETA يُحفظان فقط عند نجاح كامل (وليس من تشغيل فاشل/جزئي).
5. كشف `Partial` → حالة صفراء «مكتمل جزئيًا» ولا يبلغ 100%.

---

## 🤝 المساهمة / Contributing

PRs وIssues مرحب بها. شغّل `-SelfTest` (الثلاث لغات) قبل الإرسال:

```powershell
foreach ($l in 'ar','en','both') {
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-WindowsLanguage.Gui.ps1 -SelfTest -InterfaceLanguage $l
}
```

---

## 📜 الترخيص / License

لم يُحدد بعد — أضف ملف `LICENSE` عند اختيارك (MIT/Apache-2.0/...).  
Not specified yet — add a `LICENSE` file of your choice.