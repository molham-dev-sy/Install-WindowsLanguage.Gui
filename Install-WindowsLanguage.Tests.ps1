<#
    Static contract tests for the Windows language installer.

    Run with:  Invoke-Pester .\Install-WindowsLanguage.Tests.ps1
    (compatible with the Pester 3.4 that ships with Windows, and with Pester 5)

    These tests only read and parse the scripts. They never download, install,
    change a service, a policy or a scheduled task, and they need no elevation.
#>
#Requires -Version 5.1

$Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$Ps1Path = Join-Path $Root 'Install-WindowsLanguage.ps1'
$CmdPath = Join-Path $Root 'Install-WindowsLanguage.cmd'
$Source  = Get-Content -LiteralPath $Ps1Path -Raw
$Cmd     = Get-Content -LiteralPath $CmdPath -Raw

$Tokens = $null
$Errors = $null
[System.Management.Automation.Language.Parser]::ParseFile($Ps1Path, [ref]$Tokens, [ref]$Errors) | Out-Null
$ParseErrors = @($Errors)

Describe 'Install-WindowsLanguage.ps1 syntax' {
    It 'parses with no syntax errors' {
        $ParseErrors.Count | Should Be 0
    }

    It 'declares the new switches' {
        $Source | Should Match '\[switch\]\$DryRun'
        $Source | Should Match '\[string\]\$UiLanguage'
        $Source | Should Match "ValidateSet\('Auto', 'en', 'ar'\)"
    }
}

Describe 'Bug fixes' {
    It 'keeps the language policies and cleanup tasks after a successful install' {
        $Source | Should Match 'Restore-Services -PreserveLanguagePolicies'
        $Source | Should Match '\[switch\]\$PreserveLanguageProtection'
        $Source | Should Match 'if \(-not \$PreserveLanguageProtection\) \{'
    }

    It 'uses a named mutex instead of relying only on the journal' {
        $Source | Should Match 'System\.Threading\.Mutex'
        $Source | Should Match 'function Enter-SingleInstance'
        $Source | Should Match 'function Exit-SingleInstance'
    }

    It 'does not run a full DISM inventory on every capability check' {
        $body = [regex]::Match($Source, 'function Test-CapabilityInstalled[^\r\n]*\{(?<body>[\s\S]*?)\r?\n\}').Groups['body'].Value
        $body | Should Match '\$null -eq \$script:CapCache'
        # The old bug refreshed the inventory as the very first action of every check.
        $body | Should Not Match '(?s)^\s*Update-CapCache'
    }

    It 'installs ESD packages directly and keeps expand as a fallback' {
        $Source | Should Match 'expand\.exe'
        $Source | Should Not Match "'/Apply-Image'"
        # A language-pack .esd is an MSWIM package: DISM must be tried before expand.exe.
        $body = [regex]::Match($Source, 'function Install-LangFile[^\r\n]*\{(?<body>[\s\S]*?)\r?\n\}').Groups['body'].Value
        $body | Should Match '(?s)Add-Package.*?expand\.exe'
    }

    It 'does not touch services when the run changed nothing' {
        $Source | Should Match '\$script:StateDirty'
        $body = [regex]::Match($Source, 'function Restore-Services[^\r\n]*\{(?<body>[\s\S]*?)\r?\n\}').Groups['body'].Value
        $body | Should Match 'if \(-not \$script:StateDirty\)'
    }

    It 'treats a missing Settings translation (LXP) as informational, not a failure' {
        $Source | Should Match 'Method = ''None''; Files = @\(\); Note = ''Installed; Settings translation \(LXP\) is not in this package set'''
        # An LXP alone must not re-register the restart resume: a restart never installs it.
        $Source | Should Match 'Get-MissingCapabilities \$_ -RequiredOnly\)\.Count -gt 0'
    }
}

Describe 'Package providers' {
    It 'offers a local folder/ISO provider and never silently uses Windows Update' {
        if ($Source -notmatch "ValidateSet\('Auto', 'UUP', 'Local', 'WindowsUpdate'\)") { throw 'the Source switch does not list the new providers' }
        if ($Source -notmatch '\[string\]\$SourcePath') { throw 'the -SourcePath parameter is missing' }
        if ($Source -notmatch 'function Resolve-LocalSource') { throw 'Resolve-LocalSource is missing' }
        if ($Source -notmatch 'function Find-LocalFiles') { throw 'Find-LocalFiles is missing' }
        # The capability fallback may only reach Windows Update when it was requested.
        if ($Source -notmatch '\$Source -eq ''WindowsUpdate'' -and \(Get-Service wuauserv') { throw 'the capability fallback still reaches Windows Update by default' }
    }
}

Describe 'Launcher' {
    It 'does not hardcode a second version number' {
        $version = [regex]::Match($Source, "\`$ScriptVersion = '(?<v>[\d.]+)'").Groups['v'].Value
        $version | Should Match '^\d+\.\d+\.\d+$'
        $Cmd | Should Not Match '1\.2\.0'
        $Cmd | Should Match 'findstr'
    }

    It 'keeps arguments when elevating' {
        $Cmd | Should Match 'LWI_ARGS=%\*'
        $Cmd | Should Match 'ArgumentList \$a'
    }

    It 'does not pause a second time after the installer exits' {
        $tail = [regex]::Match($Cmd, '(?s)powershell -NoProfile -ExecutionPolicy Bypass -File .*$').Value
        $tail | Should Not Match '(?im)^\s*pause\s*$'
    }
}

Describe 'UUP dump dependency' {
    It 'still uses api.uupdump.net' {
        $Source | Should Match 'https://api\.uupdump\.net'
        $Source | Should Match "Invoke-UupApi 'listid\.php'"
        $Source | Should Match "Invoke-UupApi 'get\.php'"
    }
}
