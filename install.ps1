# SPDX-License-Identifier: AGPL-3.0-or-later
# Thin installer wrapper delegating to LispMachineLab/lispm-desktop's install.ps1.
& {
    $ErrorActionPreference = 'Stop'

    $PsExe = (Get-Process -Id $PID).Path
    if (-not $PsExe) {
        $PsExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
    }

    if ($PSScriptRoot) {
        $Sibling = Join-Path $PSScriptRoot '..\lispm-desktop\install.ps1'
        if (Test-Path -LiteralPath $Sibling -PathType Leaf) {
            & $PsExe -NoProfile -ExecutionPolicy Bypass -File $Sibling @args
            if ($LASTEXITCODE -ne 0) {
                throw "LispM installer failed with exit code $LASTEXITCODE."
            }
            return
        }
    }

    $InstallerUrl = if ($env:LISPM_INSTALLER_URL) {
        $env:LISPM_INSTALLER_URL
    } else {
        'https://raw.githubusercontent.com/LispMachineLab/lispm-desktop/main/install.ps1'
    }

    $TmpDir = if ($env:TEMP) { $env:TEMP } else { [System.IO.Path]::GetTempPath() }
    $TmpFile = Join-Path $TmpDir ("lispm-install-{0}.ps1" -f [System.Guid]::NewGuid().ToString('N'))

    try {
        Invoke-WebRequest -UseBasicParsing -Uri $InstallerUrl -OutFile $TmpFile
        & $PsExe -NoProfile -ExecutionPolicy Bypass -File $TmpFile @args
        if ($LASTEXITCODE -ne 0) {
            throw "LispM installer failed with exit code $LASTEXITCODE."
        }
    } finally {
        if (Test-Path -LiteralPath $TmpFile) {
            Remove-Item -LiteralPath $TmpFile -Force -ErrorAction SilentlyContinue
        }
    }
} @args
