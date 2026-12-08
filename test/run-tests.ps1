param(
    [switch]$ForceInstallRoundtrip
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$repoRoot = Split-Path -Parent $PSScriptRoot
$csPath = Join-Path $repoRoot 'src\ClickZip.cs'
$icoPath = Join-Path $repoRoot 'assets\clickzip.ico'
$installPs1 = Join-Path $repoRoot 'install.ps1'
$uninstallPs1 = Join-Path $repoRoot 'uninstall.ps1'

$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$cscPath = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $cscPath) {
    throw 'csc.exe not found.'
}

if (-not ('ClickZipTestWin32.FsHelper' -as [type])) {
    Add-Type -Namespace 'ClickZipTestWin32' -Name 'FsHelper' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(
    string lpFileName, uint dwDesiredAccess, uint dwShareMode, System.IntPtr lpSecurityAttributes,
    uint dwCreationDisposition, uint dwFlagsAndAttributes, System.IntPtr hTemplateFile);

public static string ReadUtf8LongPath(string path) {
    string ext = path.StartsWith("\\\\?\\") ? path : "\\\\?\\" + System.IO.Path.GetFullPath(path);
    using (var handle = CreateFileW(ext, 0x80000000u, 1u, System.IntPtr.Zero, 3u, 0x80u, System.IntPtr.Zero)) {
        if (handle.IsInvalid) {
            throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error());
        }
        using (var fs = new System.IO.FileStream(handle, System.IO.FileAccess.Read))
        using (var sr = new System.IO.StreamReader(fs, System.Text.Encoding.UTF8)) {
            return sr.ReadToEnd();
        }
    }
}
'@
}

$workRoot = Join-Path $env:TEMP ("clickzip-test-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null

$testExe = Join-Path $workRoot 'ClickZip.exe'
$passed = 0
$failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function New-TestZip {
    param(
        [string]$ZipPath,
        [hashtable]$Files,
        [string[]]$EmptyDirs = @()
    )
    $parent = Split-Path -Parent $ZipPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $fs = [System.IO.File]::Open($ZipPath, [System.IO.FileMode]::Create)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false, [System.Text.Encoding]::UTF8)
        try {
            foreach ($dirEntry in $EmptyDirs) {
                $normDir = $dirEntry.TrimStart('/')
                if (-not $normDir.EndsWith('/')) { $normDir += '/' }
                [void]$archive.CreateEntry($normDir)
            }
            foreach ($key in $Files.Keys) {
                $entry = $archive.CreateEntry($key)
                $val = $Files[$key]
                $bytes = if ($val -is [byte[]]) { $val } else { [System.Text.Encoding]::UTF8.GetBytes([string]$val) }
                $stream = $entry.Open()
                try {
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally {
                    $stream.Dispose()
                }
            }
        }
        finally {
            $archive.Dispose()
        }
    }
    finally {
        $fs.Dispose()
    }
}

function Invoke-ClickZip {
    param(
        [string]$ExePath,
        [string[]]$Arguments
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExePath
    $quotedArgs = $Arguments | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }
    $psi.Arguments = $quotedArgs -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return [pscustomobject]@{
        ExitCode = $proc.ExitCode
        StdOut = $stdout
        StdErr = $stderr
    }
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    $caseDir = Join-Path $workRoot ($Name -replace '[^a-zA-Z0-9_-]', '_')
    New-Item -ItemType Directory -Path $caseDir -Force | Out-Null
    try {
        & $Body $caseDir
        Write-Host "[PASS] $Name"
        $script:passed++
    }
    catch {
        Write-Host "[FAIL] $Name -> $($_.Exception.Message)"
        $script:failed++
    }
}

try {
    Write-Host "Compiling ClickZip.cs with $cscPath..."
    $testCompileArgs = @(
        '/nologo',
        '/target:winexe',
        '/optimize+',
        '/platform:anycpu',
        '/r:System.dll',
        '/r:System.Core.dll',
        '/r:System.Drawing.dll',
        '/r:System.Windows.Forms.dll',
        '/r:System.IO.Compression.dll',
        '/r:System.IO.Compression.FileSystem.dll',
        "/win32icon:$icoPath",
        "/out:$testExe",
        $csPath
    )
    $compileOut = & $cscPath @testCompileArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Compile error:`n$($compileOut | Out-String)"
    }
    Assert-True (Test-Path -LiteralPath $testExe) 'Compiled test ClickZip.exe exists'

    Run-Test '01_SingleTopFolder' {
        param($dir)
        $zip = Join-Path $dir 'bundle.zip'
        New-TestZip -ZipPath $zip -EmptyDirs @('project/', 'project/sub/') -Files @{
            'project/hello.txt' = 'hi'
            'project/sub/a.txt' = 'nested'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'project\hello.txt')) 'project/hello.txt exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'project\sub\a.txt')) 'project/sub/a.txt exists'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir 'bundle'))) 'No outer bundle wrapper'
    }

    Run-Test '02_SingleTopFolder_NoDirEntry' {
        param($dir)
        $zip = Join-Path $dir 'wrap.zip'
        New-TestZip -ZipPath $zip -Files @{
            'onlyfiles/a.txt' = 'alpha'
            'onlyfiles/b.txt' = 'beta'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'onlyfiles\a.txt')) 'onlyfiles/a.txt exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'onlyfiles\b.txt')) 'onlyfiles/b.txt exists'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir 'wrap'))) 'No outer wrap folder'
    }

    Run-Test '03_MacZip_IgnoreJunk' {
        param($dir)
        $zip = Join-Path $dir 'design-pack.zip'
        New-TestZip -ZipPath $zip -EmptyDirs @('design/', '__MACOSX/', '__MACOSX/design/') -Files @{
            'design/hero.png' = 'pngbytes'
            '__MACOSX/design/._hero.png' = 'appledouble'
            '__MACOSX/._design' = 'appledouble'
            '.DS_Store' = 'finder'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'design\hero.png')) 'design/hero.png extracted directly'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir '__MACOSX'))) 'No __MACOSX created'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir '.DS_Store'))) 'No root .DS_Store created'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir 'design-pack'))) 'No outer design-pack wrapper'
    }

    Run-Test '04_MultipleRootItems_WrapsToZipName' {
        param($dir)
        $zip = Join-Path $dir 'loose-assets.zip'
        New-TestZip -ZipPath $zip -Files @{
            'a.txt' = '1'
            'b.txt' = '2'
            'sub/c.txt' = '3'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'loose-assets\a.txt')) 'loose-assets/a.txt exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'loose-assets\b.txt')) 'loose-assets/b.txt exists'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'loose-assets\sub\c.txt')) 'loose-assets/sub/c.txt exists'
    }

    Run-Test '05_SingleRootFile_ExtractsDirectly' {
        param($dir)
        $zip = Join-Path $dir 'notes-archive.zip'
        New-TestZip -ZipPath $zip -Files @{
            'readme.txt' = 'hello world'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        $extracted = Join-Path $dir 'readme.txt'
        Assert-True (Test-Path -LiteralPath $extracted) 'readme.txt extracted directly'
        Assert-True ((Get-Content -LiteralPath $extracted -Raw) -eq 'hello world') 'content matches'
    }

    Run-Test '06_Collision_Folder_Numbering' {
        param($dir)
        $origDir = Join-Path $dir 'project'
        New-Item -ItemType Directory -Path $origDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $origDir 'original.txt') -Value 'keep me' -NoNewline

        $zip = Join-Path $dir 'project.zip'
        New-TestZip -ZipPath $zip -Files @{ 'project/new.txt' = 'v2' }

        $res1 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res1.ExitCode -eq 0) 'First extract ok'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'project 2\new.txt')) 'project 2 created'
        Assert-True ((Get-Content -LiteralPath (Join-Path $origDir 'original.txt') -Raw) -eq 'keep me') 'original untouched'

        $res2 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res2.ExitCode -eq 0) 'Second extract ok'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'project 3\new.txt')) 'project 3 created'
    }

    Run-Test '07_Collision_SingleFile_Numbering' {
        param($dir)
        $origFile = Join-Path $dir 'readme.txt'
        Set-Content -LiteralPath $origFile -Value 'original' -NoNewline

        $zip = Join-Path $dir 'single.zip'
        New-TestZip -ZipPath $zip -Files @{ 'readme.txt' = 'new' }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) 'Extract ok'
        Assert-True ((Get-Content -LiteralPath $origFile -Raw) -eq 'original') 'original file untouched'
        $copy2 = Join-Path $dir 'readme 2.txt'
        Assert-True (Test-Path -LiteralPath $copy2) 'readme 2.txt created'
        Assert-True ((Get-Content -LiteralPath $copy2 -Raw) -eq 'new') 'readme 2.txt content matches'
    }

    Run-Test '08_SpacesAndSpecialCharsInPath' {
        param($dir)
        $subDir = Join-Path $dir 'My Folder (1) & Stuff'
        New-Item -ItemType Directory -Path $subDir -Force | Out-Null
        $zip = Join-Path $subDir 'my zip.zip'
        New-TestZip -ZipPath $zip -Files @{ 'a.txt' = 'ok'; 'b.txt' = 'ok2' }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        Assert-True (Test-Path -LiteralPath (Join-Path $subDir 'my zip\a.txt')) 'Extracted cleanly inside path with spaces & &'
    }

    Run-Test '09_UnicodeFilenames' {
        param($dir)
        $eAcute = [char]0x00E9
        $ja1 = [char]0x65E5
        $ja2 = [char]0x672C
        $ja3 = [char]0x8A9E
        $folder = "caf${eAcute}"
        $fileName = "r${eAcute}sum${eAcute}-${ja1}${ja2}${ja3}.txt"
        $entryPath = "$folder/$fileName"

        $zip = Join-Path $dir 'unicode.zip'
        New-TestZip -ZipPath $zip -Files @{ $entryPath = 'bonjour' }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        $expected = Join-Path (Join-Path $dir $folder) $fileName
        Assert-True (Test-Path -LiteralPath $expected) "Unicode file exists: $expected"
        Assert-True ((Get-Content -LiteralPath $expected -Raw) -eq 'bonjour') 'Unicode content matches'
    }

    Run-Test '10_EmptyZip_And_EmptySubdir' {
        param($dir)
        $emptyZip = Join-Path $dir 'blank.zip'
        New-TestZip -ZipPath $emptyZip -Files @{}
        $res1 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $emptyZip)
        Assert-True ($res1.ExitCode -eq 0) 'Empty zip extract ok'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'blank') -PathType Container) 'blank folder created'

        $subZip = Join-Path $dir 'with-empty-dir.zip'
        New-TestZip -ZipPath $subZip -EmptyDirs @('box/', 'box/empty_sub/') -Files @{ 'box/file.txt' = 'x' }
        $res2 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $subZip)
        Assert-True ($res2.ExitCode -eq 0) 'Subdir zip extract ok'
        Assert-True (Test-Path -LiteralPath (Join-Path $dir 'box\empty_sub') -PathType Container) 'empty_sub preserved'
    }

    Run-Test '11_ZipSlip_Blocked' {
        param($dir)
        $sub = Join-Path $dir 'inside'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        $zip = Join-Path $sub 'evil.zip'
        New-TestZip -ZipPath $zip -Files @{ '../../escaped.txt' = 'pwned' }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -ne 0) 'Zip Slip returned non-zero exit code'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dir 'escaped.txt'))) 'escaped.txt was NOT created outside'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workRoot 'escaped.txt'))) 'escaped.txt not in parent'
        $tmpDirs = Get-ChildItem -LiteralPath $sub -Directory -Force | Where-Object { $_.Name -like '.clickzip-tmp-*' }
        Assert-True ($tmpDirs.Count -eq 0) 'Zero staging dirs left behind'
    }

    Run-Test '12_CorruptZip_CleanFailure' {
        param($dir)
        $zip = Join-Path $dir 'broken.zip'
        [System.IO.File]::WriteAllBytes($zip, [byte[]](1, 2, 3, 4, 5, 6, 7, 8))

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -ne 0) 'Corrupt zip returned non-zero exit code'
        $tmpDirs = Get-ChildItem -LiteralPath $dir -Directory -Force | Where-Object { $_.Name -like '.clickzip-tmp-*' }
        Assert-True ($tmpDirs.Count -eq 0) 'Zero staging dirs left behind'
    }

    Run-Test '13_EncryptedZip_FriendlyError' {
        param($dir)
        $zip = Join-Path $dir 'locked.zip'
        New-TestZip -ZipPath $zip -Files @{ 'secret.txt' = 'topsecret' }

        $bytes = [System.IO.File]::ReadAllBytes($zip)
        $bytes[6] = $bytes[6] -bor 0x01
        for ($i = 0; $i -le $bytes.Length - 46; $i++) {
            if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4B -and $bytes[$i + 2] -eq 0x01 -and $bytes[$i + 3] -eq 0x02) {
                $bytes[$i + 8] = $bytes[$i + 8] -bor 0x01
            }
        }
        [System.IO.File]::WriteAllBytes($zip, $bytes)

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -ne 0) 'Encrypted zip returned non-zero exit code'
        Assert-True ($res.StdErr -match 'password-protected') "Friendly message expected, got: $($res.StdErr)"
        $tmpDirs = Get-ChildItem -LiteralPath $dir -Directory -Force | Where-Object { $_.Name -like '.clickzip-tmp-*' }
        Assert-True ($tmpDirs.Count -eq 0) 'Zero staging dirs left behind'
    }

    Run-Test '14_Batch200Files' {
        param($dir)
        $files = @{}
        for ($i = 1; $i -le 200; $i++) {
            $bucket = ($i % 10)
            $files["pack/dir_$bucket/item_$i.txt"] = "payload-$i"
        }
        $zip = Join-Path $dir 'batch.zip'
        New-TestZip -ZipPath $zip -Files $files

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode)"
        $extractedFiles = Get-ChildItem -LiteralPath (Join-Path $dir 'pack') -Recurse -File
        Assert-True ($extractedFiles.Count -eq 200) "Expected 200 files, got $($extractedFiles.Count)"
    }

    Run-Test '15_Install_And_Uninstall_Roundtrip' {
        param($dir)
        $installDir = Join-Path $env:LOCALAPPDATA 'ClickZip'
        if ((Test-Path -LiteralPath $installDir) -and -not $ForceInstallRoundtrip) {
            Write-Host '  (Skipping Test 15: existing ClickZip installation detected; pass -ForceInstallRoundtrip to run)'
            return
        }

        $installedExe = Join-Path $installDir 'ClickZip.exe'
        $installedUninstallPs1 = Join-Path $installDir 'uninstall.ps1'

        $didInstall = $false
        try {
            & $installPs1 -NoPrompt | Out-Null
            $didInstall = $true

            Assert-True (Test-Path -LiteralPath $installedExe) 'Installed ClickZip.exe exists'
            Assert-True (Test-Path -LiteralPath $installedUninstallPs1) 'Installed uninstall.ps1 exists'
            Assert-True (Test-Path -LiteralPath 'HKCU:\Software\Classes\ClickZip.ZipFile\shell\open\command') 'ProgID open command registered'
            Assert-True (Test-Path -LiteralPath 'HKCU:\Software\Classes\Applications\ClickZip.exe\shell\open\command') 'Applications command registered'
            Assert-True (Test-Path -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ClickZip') 'Uninstall entry registered'

            $openWithProp = (Get-Item -LiteralPath 'HKCU:\Software\Classes\.zip\OpenWithProgids').GetValue('ClickZip.ZipFile', $null)
            Assert-True ($null -ne $openWithProp) 'OpenWithProgids has ClickZip.ZipFile'

            $regAppProp = (Get-Item -LiteralPath 'HKCU:\Software\RegisteredApplications').GetValue('ClickZip', $null)
            Assert-True ($regAppProp -eq 'Software\ClickZip\Capabilities') 'RegisteredApplications has ClickZip'

            $iconVal = (Get-Item -LiteralPath 'HKCU:\Software\Classes\ClickZip.ZipFile\DefaultIcon').GetValue('', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            Assert-True ($iconVal -eq '%SystemRoot%\System32\zipfldr.dll,0') "DefaultIcon value expected, got: $iconVal"

            $zip = Join-Path $dir 'smoke.zip'
            New-TestZip -ZipPath $zip -Files @{ 'hello/world.txt' = 'installed-ok' }
            $res = Invoke-ClickZip -ExePath $installedExe -Arguments @('--no-ui', $zip)
            Assert-True ($res.ExitCode -eq 0) "Installed ClickZip.exe exit=$($res.ExitCode)"
            Assert-True (Test-Path -LiteralPath (Join-Path $dir 'hello\world.txt')) 'Installed exe extracted smoke zip'

            # Exercise self-delete path by running the installed uninstall.ps1 directly.
            $uninstArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$installedUninstallPs1`" -NoPrompt"
            $uninstProc = Start-Process -FilePath 'powershell.exe' `
                -ArgumentList $uninstArgs `
                -WorkingDirectory $env:TEMP -WindowStyle Hidden -PassThru -Wait
            Assert-True ($uninstProc.ExitCode -eq 0) "Self-uninstall exited $($uninstProc.ExitCode)"

            $deadline = (Get-Date).AddSeconds(8)
            while ((Test-Path -LiteralPath $installDir) -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 250
            }

            Assert-True (-not (Test-Path -LiteralPath $installDir)) 'Install dir self-deleted cleanly'
            Assert-True (-not (Test-Path -LiteralPath 'HKCU:\Software\Classes\ClickZip.ZipFile')) 'ProgID removed'
            Assert-True (-not (Test-Path -LiteralPath 'HKCU:\Software\Classes\Applications\ClickZip.exe')) 'Applications key removed'
            Assert-True (-not (Test-Path -LiteralPath 'HKCU:\Software\ClickZip')) 'Capabilities key removed'
            Assert-True (-not (Test-Path -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ClickZip')) 'Uninstall key removed'

            $openWithAfter = (Get-Item -LiteralPath 'HKCU:\Software\Classes\.zip\OpenWithProgids').GetValue('ClickZip.ZipFile', $null)
            Assert-True ($null -eq $openWithAfter) 'OpenWithProgids ClickZip.ZipFile removed'

            $regAppAfter = (Get-Item -LiteralPath 'HKCU:\Software\RegisteredApplications').GetValue('ClickZip', $null)
            Assert-True ($null -eq $regAppAfter) 'RegisteredApplications ClickZip removed'
            $didInstall = $false
        }
        finally {
            if ($didInstall) {
                & $uninstallPs1 -NoPrompt | Out-Null
            }
        }
    }

    Run-Test '16_DotSlashPrefix_PreservesFiles' {
        param($dir)
        $zip = Join-Path $dir 'dotslash.zip'
        New-TestZip -ZipPath $zip -Files @{
            './proj/a.txt' = 'kept-content'
        }
        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        $expected = Join-Path $dir 'proj\a.txt'
        Assert-True (Test-Path -LiteralPath $expected) 'proj/a.txt extracted cleanly'
        Assert-True ((Get-Content -LiteralPath $expected -Raw) -eq 'kept-content') 'content preserved'
    }

    Run-Test '17_DotOnlyNames_NoDataLoss' {
        param($dir)
        $sub1 = Join-Path $dir 'folder_dots'
        New-Item -ItemType Directory -Path $sub1 -Force | Out-Null
        $zip1 = Join-Path $sub1 'dots-folder.zip'
        New-TestZip -ZipPath $zip1 -Files @{ '.../a.txt' = 'inside-dots' }
        $res1 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip1)
        Assert-True ($res1.ExitCode -eq 0) "Folder dots ExitCode=$($res1.ExitCode) Err=$($res1.StdErr)"
        Assert-True ((Get-Content -LiteralPath (Join-Path $sub1 'item\a.txt') -Raw) -eq 'inside-dots') 'Sanitized folder retained file'

        $sub2 = Join-Path $dir 'file_dots'
        New-Item -ItemType Directory -Path $sub2 -Force | Out-Null
        $zip2 = Join-Path $sub2 'dots-file.zip'
        New-TestZip -ZipPath $zip2 -Files @{ '...' = 'dot-file-body' }
        $res2 = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip2)
        Assert-True ($res2.ExitCode -eq 0) "File dots ExitCode=$($res2.ExitCode) Err=$($res2.StdErr)"
        Assert-True ((Get-Content -LiteralPath (Join-Path $sub2 'item') -Raw) -eq 'dot-file-body') 'Sanitized single file retained content'
    }

    Run-Test '18_LongPath_Over260Chars' {
        param($dir)
        $segA = 'a' * 90
        $segB = 'b' * 90
        $segC = 'c' * 90
        $entryPath = "deep/$segA/$segB/$segC/longfile.txt"
        $zip = Join-Path $dir 'longpath.zip'
        New-TestZip -ZipPath $zip -Files @{ $entryPath = 'long-path-ok' }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        $expected = Join-Path $dir "deep\$segA\$segB\$segC\longfile.txt"
        Assert-True ($expected.Length -gt 280) "Expected path length > 280, got $($expected.Length)"
        $body = [ClickZipTestWin32.FsHelper]::ReadUtf8LongPath($expected)
        Assert-True ($body -eq 'long-path-ok') "Long path file content mismatch: $body"
    }

    Run-Test '19_MarkOfTheWeb_Preserved' {
        param($dir)
        $zip = Join-Path $dir 'downloaded.zip'
        New-TestZip -ZipPath $zip -Files @{ 'payload.txt' = 'from-web' }
        Set-Content -LiteralPath $zip -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3"

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        $extracted = Join-Path $dir 'payload.txt'
        Assert-True (Test-Path -LiteralPath $extracted) 'payload.txt extracted'
        $zone = Get-Content -LiteralPath $extracted -Stream 'Zone.Identifier' -Raw -ErrorAction Stop
        Assert-True ($zone -match 'ZoneId=3') "Expected ZoneId=3 on extracted file, got: $zone"
    }

    Run-Test '20_LegacyOemCodePage_DistinctFiles' {
        param($dir)
        $zip = Join-Path $dir 'oem-legacy.zip'
        New-TestZip -ZipPath $zip -Files @{
            'cafX.txt' = 'acute'
            'cafY.txt' = 'grave'
        }

        # Clear UTF-8 flag (bit 11 = 0x0800) if set and replace X/Y with OEM CP437 bytes 0x82 and 0x8A.
        $bytes = [System.IO.File]::ReadAllBytes($zip)
        for ($i = 0; $i -lt $bytes.Length - 8; $i++) {
            if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4B -and $bytes[$i + 2] -eq 0x03 -and $bytes[$i + 3] -eq 0x04) {
                $bytes[$i + 7] = $bytes[$i + 7] -band 0xF7
            }
            if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4B -and $bytes[$i + 2] -eq 0x01 -and $bytes[$i + 3] -eq 0x02) {
                $bytes[$i + 9] = $bytes[$i + 9] -band 0xF7
            }
            if ($bytes[$i] -eq 0x63 -and $bytes[$i + 1] -eq 0x61 -and $bytes[$i + 2] -eq 0x66 -and $bytes[$i + 4] -eq 0x2E) {
                if ($bytes[$i + 3] -eq 0x58) { $bytes[$i + 3] = 0x82 }
                elseif ($bytes[$i + 3] -eq 0x59) { $bytes[$i + 3] = 0x8A }
            }
        }
        [System.IO.File]::WriteAllBytes($zip, $bytes)

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"

        $oemCp = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
        $oemEnc = [System.Text.Encoding]::GetEncoding($oemCp)
        $name1 = 'caf' + $oemEnc.GetString([byte[]](0x82)) + '.txt'
        $name2 = 'caf' + $oemEnc.GetString([byte[]](0x8A)) + '.txt'

        $outFolder = Join-Path $dir 'oem-legacy'
        $extractedFiles = Get-ChildItem -LiteralPath $outFolder -File
        Assert-True ($extractedFiles.Count -eq 2) "Expected 2 distinct files, got $($extractedFiles.Count)"
        Assert-True ((Get-Content -LiteralPath (Join-Path $outFolder $name1) -Raw) -eq 'acute') 'First OEM file preserved'
        Assert-True ((Get-Content -LiteralPath (Join-Path $outFolder $name2) -Raw) -eq 'grave') 'Second OEM file preserved'
    }

    Run-Test '21_IntraArchiveCollision_NoOverwrite' {
        param($dir)
        $zip = Join-Path $dir 'dups.zip'
        New-TestZip -ZipPath $zip -Files @{
            'a?.txt' = 'first'
            'a*.txt' = 'second'
        }

        $res = Invoke-ClickZip -ExePath $testExe -Arguments @('--no-ui', $zip)
        Assert-True ($res.ExitCode -eq 0) "ExitCode=$($res.ExitCode) Err=$($res.StdErr)"
        $outFolder = Join-Path $dir 'dups'
        $files = Get-ChildItem -LiteralPath $outFolder -File | Sort-Object Name
        Assert-True ($files.Count -eq 2) "Expected 2 files without overwrite, got $($files.Count)"
        $contents = @((Get-Content -LiteralPath $files[0].FullName -Raw), (Get-Content -LiteralPath $files[1].FullName -Raw))
        Assert-True (($contents -contains 'first') -and ($contents -contains 'second')) 'Both colliding entry contents preserved'
    }

    Run-Test '22_EmbeddedAppIcon' {
        param($dir)
        Assert-True (Test-Path -LiteralPath $icoPath) 'assets/clickzip.ico exists'
        $extracted = [System.Drawing.Icon]::ExtractAssociatedIcon($testExe)
        Assert-True ($null -ne $extracted) 'Extracted associated icon is not null'
        try {
            Assert-True ($extracted.Width -gt 0 -and $extracted.Height -gt 0) 'Extracted icon has positive dimensions'
        }
        finally {
            $extracted.Dispose()
        }
    }
}
finally {
    if (Test-Path -LiteralPath $workRoot) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Results: $passed passed, $failed failed"
if ($failed -gt 0) {
    exit 1
}
exit 0
