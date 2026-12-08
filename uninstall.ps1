param(
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'

function Remove-RegistryTree {
    param([string]$KeyPath)
    if (Test-Path -LiteralPath $KeyPath) {
        Remove-Item -LiteralPath $KeyPath -Recurse -Force
    }
}

function Remove-RegistryPropertyIfPresent {
    param(
        [string]$KeyPath,
        [string]$PropertyName
    )
    if (Test-Path -LiteralPath $KeyPath) {
        $item = Get-Item -LiteralPath $KeyPath
        if ($null -ne $item.GetValue($PropertyName, $null)) {
            Remove-ItemProperty -LiteralPath $KeyPath -Name $PropertyName -Force
        }
    }
}

function Notify-ShellAssociations {
    if (-not ('ClickZipShellNative.Shell32' -as [type])) {
        Add-Type -Namespace 'ClickZipShellNative' -Name 'Shell32' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll")]
public static extern void SHChangeNotify(int wEventId, int uFlags, System.IntPtr dwItem1, System.IntPtr dwItem2);
'@
    }
    [ClickZipShellNative.Shell32]::SHChangeNotify(0x08000000, 0x0000, [IntPtr]::Zero, [IntPtr]::Zero)
}

Write-Host 'Removing ClickZip registry entries...'

Remove-RegistryTree -KeyPath 'HKCU:\Software\Classes\ClickZip.ZipFile'
Remove-RegistryTree -KeyPath 'HKCU:\Software\Classes\Applications\ClickZip.exe'
Remove-RegistryPropertyIfPresent -KeyPath 'HKCU:\Software\Classes\.zip\OpenWithProgids' -PropertyName 'ClickZip.ZipFile'
Remove-RegistryTree -KeyPath 'HKCU:\Software\ClickZip'
Remove-RegistryPropertyIfPresent -KeyPath 'HKCU:\Software\RegisteredApplications' -PropertyName 'ClickZip'
Remove-RegistryTree -KeyPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ClickZip'

Notify-ShellAssociations

$installDir = Join-Path $env:LOCALAPPDATA 'ClickZip'
if (Test-Path -LiteralPath $installDir) {
    $exePath = Join-Path $installDir 'ClickZip.exe'
    try {
        Get-Process -Name 'ClickZip' -ErrorAction SilentlyContinue | Where-Object {
            $_.Path -and [string]::Equals($_.Path, $exePath, [System.StringComparison]::OrdinalIgnoreCase)
        } | ForEach-Object {
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }
    }
    catch {}

    $runningFromInstallDir = $false
    if ($PSScriptRoot) {
        $normScriptRoot = [System.IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
        $normInstallDir = [System.IO.Path]::GetFullPath($installDir).TrimEnd('\')
        if ([string]::Equals($normScriptRoot, $normInstallDir, [System.StringComparison]::OrdinalIgnoreCase)) {
            $runningFromInstallDir = $true
        }
    }

    if ($runningFromInstallDir) {
        if (Test-Path -LiteralPath $exePath) {
            Remove-Item -LiteralPath $exePath -Force -ErrorAction SilentlyContinue
        }
        $cmdLine = "/c ping -n 3 127.0.0.1 >nul & rmdir /s /q `"$installDir`""
        Start-Process -FilePath 'cmd.exe' -ArgumentList $cmdLine -WorkingDirectory $env:TEMP -WindowStyle Hidden
    }
    else {
        Remove-Item -LiteralPath $installDir -Recurse -Force
    }
}

Write-Host ''
Write-Host 'ClickZip has been uninstalled.'
Write-Host 'If .zip files still ask which app to use, right-click any .zip -> Open with -> Choose another app -> File Explorer -> Always.'
Write-Host ''
