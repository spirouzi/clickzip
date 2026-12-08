param(
    [switch]$NoPrompt,
    [string]$SourceFile
)

$ErrorActionPreference = 'Stop'

function Find-CscPath {
    $candidates = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    throw 'Could not find the built-in .NET Framework compiler (csc.exe).'
}

function Set-RegistryStringValue {
    param(
        [string]$KeyPath,
        [string]$Name,
        [string]$Value,
        [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::String
    )
    $subKeyPath = $KeyPath -replace '^HKCU:\\', ''
    $regKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($subKeyPath)
    if ($null -eq $regKey) {
        throw "Could not open registry key: $KeyPath"
    }
    try {
        $regKey.SetValue($Name, $Value, $Kind)
    }
    finally {
        $regKey.Dispose()
    }
}

function Set-RegistryDWordValue {
    param(
        [string]$KeyPath,
        [string]$Name,
        [int]$Value
    )
    $subKeyPath = $KeyPath -replace '^HKCU:\\', ''
    $regKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($subKeyPath)
    if ($null -eq $regKey) {
        throw "Could not open registry key: $KeyPath"
    }
    try {
        $regKey.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]::DWord)
    }
    finally {
        $regKey.Dispose()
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

$cscPath = Find-CscPath
$tempFiles = @()

try {
    $csPath = $null
    $icoPath = $null
    $localUninstallPs1 = $null
    $localUninstallCmd = $null

    if (-not [string]::IsNullOrWhiteSpace($SourceFile)) {
        if (-not (Test-Path -LiteralPath $SourceFile)) {
            throw "Source file not found: $SourceFile"
        }
        $csPath = (Resolve-Path -LiteralPath $SourceFile).Path
        $srcDir = Split-Path -Parent $csPath
        $repoGuess = Split-Path -Parent $srcDir
        if (Test-Path -LiteralPath (Join-Path $repoGuess 'assets\clickzip.ico')) {
            $icoPath = Join-Path $repoGuess 'assets\clickzip.ico'
        }
        if (Test-Path -LiteralPath (Join-Path $repoGuess 'uninstall.ps1')) {
            $localUninstallPs1 = Join-Path $repoGuess 'uninstall.ps1'
        }
        if (Test-Path -LiteralPath (Join-Path $repoGuess 'uninstall.cmd')) {
            $localUninstallCmd = Join-Path $repoGuess 'uninstall.cmd'
        }
    }
    elseif ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'src\ClickZip.cs'))) {
        $csPath = Join-Path $PSScriptRoot 'src\ClickZip.cs'
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'assets\clickzip.ico')) {
            $icoPath = Join-Path $PSScriptRoot 'assets\clickzip.ico'
        }
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'uninstall.ps1')) {
            $localUninstallPs1 = Join-Path $PSScriptRoot 'uninstall.ps1'
        }
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'uninstall.cmd')) {
            $localUninstallCmd = Join-Path $PSScriptRoot 'uninstall.cmd'
        }
    }
    else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $baseUrl = 'https://raw.githubusercontent.com/spirouzi/clickzip/main'
        $tempCs = Join-Path $env:TEMP ("ClickZip-" + [Guid]::NewGuid().ToString('N') + '.cs')
        $tempFiles += $tempCs
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/src/ClickZip.cs" -OutFile $tempCs
            $csPath = $tempCs
        }
        catch {
            throw "Could not download src/ClickZip.cs from GitHub ($($_.Exception.Message)). If the repository is private, click Code -> Download ZIP on GitHub, extract it, and double-click install.cmd."
        }

        $tempIco = Join-Path $env:TEMP ("ClickZip-" + [Guid]::NewGuid().ToString('N') + '.ico')
        $tempFiles += $tempIco
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/assets/clickzip.ico" -OutFile $tempIco
            $icoPath = $tempIco
        }
        catch {
            Write-Warning 'Could not fetch assets/clickzip.ico; building without embedded icon.'
        }
    }

    $installDir = Join-Path $env:LOCALAPPDATA 'ClickZip'
    if (-not (Test-Path -LiteralPath $installDir)) {
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    }

    $exePath = Join-Path $installDir 'ClickZip.exe'
    $tempExe = Join-Path $installDir ("ClickZip-" + [Guid]::NewGuid().ToString('N') + '.tmp.exe')
    $tempFiles += $tempExe

    $compileArgs = @(
        '/nologo',
        '/target:winexe',
        '/optimize+',
        '/platform:anycpu',
        '/r:System.dll',
        '/r:System.Core.dll',
        '/r:System.Drawing.dll',
        '/r:System.Windows.Forms.dll',
        '/r:System.IO.Compression.dll',
        '/r:System.IO.Compression.FileSystem.dll'
    )
    if ($icoPath -and (Test-Path -LiteralPath $icoPath)) {
        $compileArgs += "/win32icon:$icoPath"
    }
    $compileArgs += "/out:$tempExe"
    $compileArgs += $csPath

    Write-Host 'Building ClickZip.exe...'
    $compileOutput = & $cscPath @compileArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        $details = ($compileOutput | Out-String).Trim()
        throw "Compilation failed:`n$details"
    }

    Move-Item -LiteralPath $tempExe -Destination $exePath -Force

    $installedUninstallPs1 = Join-Path $installDir 'uninstall.ps1'
    $installedUninstallCmd = Join-Path $installDir 'uninstall.cmd'

    if ($localUninstallPs1) {
        Copy-Item -LiteralPath $localUninstallPs1 -Destination $installedUninstallPs1 -Force
    }
    else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/spirouzi/clickzip/main/uninstall.ps1' -OutFile $installedUninstallPs1
    }

    if ($localUninstallCmd) {
        Copy-Item -LiteralPath $localUninstallCmd -Destination $installedUninstallCmd -Force
    }

    foreach ($installedFile in @($exePath, $installedUninstallPs1, $installedUninstallCmd)) {
        if (Test-Path -LiteralPath $installedFile) {
            try { Unblock-File -LiteralPath $installedFile -ErrorAction SilentlyContinue } catch {}
        }
    }

    Write-Host 'Registering ClickZip for .zip files (current user)...'

    $progIdKey = 'HKCU:\Software\Classes\ClickZip.ZipFile'
    Set-RegistryStringValue -KeyPath $progIdKey -Name '' -Value 'ZIP Archive (ClickZip)'
    Set-RegistryStringValue -KeyPath $progIdKey -Name 'FriendlyTypeName' -Value 'ZIP Archive'
    Set-RegistryStringValue -KeyPath "$progIdKey\DefaultIcon" -Name '' -Value '%SystemRoot%\System32\zipfldr.dll,0' -Kind ([Microsoft.Win32.RegistryValueKind]::ExpandString)
    Set-RegistryStringValue -KeyPath "$progIdKey\shell\open" -Name '' -Value 'Extract with ClickZip'
    Set-RegistryStringValue -KeyPath "$progIdKey\shell\open" -Name 'FriendlyAppName' -Value 'ClickZip'
    Set-RegistryStringValue -KeyPath "$progIdKey\shell\open\command" -Name '' -Value "`"$exePath`" `"%1`""

    $appKey = 'HKCU:\Software\Classes\Applications\ClickZip.exe'
    Set-RegistryStringValue -KeyPath $appKey -Name 'FriendlyAppName' -Value 'ClickZip'
    Set-RegistryStringValue -KeyPath $appKey -Name 'ApplicationIcon' -Value "$exePath,0"
    Set-RegistryStringValue -KeyPath "$appKey\SupportedTypes" -Name '.zip' -Value ''
    Set-RegistryStringValue -KeyPath "$appKey\shell\open\command" -Name '' -Value "`"$exePath`" `"%1`""

    Set-RegistryStringValue -KeyPath 'HKCU:\Software\Classes\.zip\OpenWithProgids' -Name 'ClickZip.ZipFile' -Value ''

    $capKey = 'HKCU:\Software\ClickZip\Capabilities'
    Set-RegistryStringValue -KeyPath $capKey -Name 'ApplicationName' -Value 'ClickZip'
    Set-RegistryStringValue -KeyPath $capKey -Name 'ApplicationDescription' -Value 'Double-click to unzip files like macOS Archive Utility.'
    Set-RegistryStringValue -KeyPath "$capKey\FileAssociations" -Name '.zip' -Value 'ClickZip.ZipFile'

    Set-RegistryStringValue -KeyPath 'HKCU:\Software\RegisteredApplications' -Name 'ClickZip' -Value 'Software\ClickZip\Capabilities'

    $uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ClickZip'
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'DisplayName' -Value 'ClickZip'
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'Publisher' -Value 'spirouzi'
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'DisplayVersion' -Value '0.1.0'
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'InstallLocation' -Value $installDir
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'DisplayIcon' -Value "$exePath,0"
    Set-RegistryStringValue -KeyPath $uninstallKey -Name 'UninstallString' -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$installedUninstallPs1`""
    Set-RegistryDWordValue -KeyPath $uninstallKey -Name 'NoModify' -Value 1
    Set-RegistryDWordValue -KeyPath $uninstallKey -Name 'NoRepair' -Value 1

    Notify-ShellAssociations

    Write-Host ''
    Write-Host "ClickZip installed to: $exePath"
    Write-Host ''
    Write-Host 'One quick Windows step to make it your default for .zip files:'
    Write-Host '  1. Right-click any .zip file'
    Write-Host '  2. Click Open with -> Choose another app'
    Write-Host '  3. Select ClickZip and click Always'
    Write-Host ''
}
finally {
    foreach ($tmp in $tempFiles) {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}
