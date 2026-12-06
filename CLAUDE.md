# PopZip

Single-file Windows 10/11 `.zip` extractor mimicking macOS Archive Utility.

## Architecture

- `src/PopZip.cs` — Entire application (`.NET Framework 4.x`, **C# 5 syntax only**). Must compile cleanly with Windows' built-in `csc.exe` (`Framework64\v4.0.30319\csc.exe`) with zero NuGet packages or SDK installs.
- `install.ps1` / `install.cmd` — Compiles `src/PopZip.cs` to `%LOCALAPPDATA%\PopZip\PopZip.exe` and registers per-user HKCU ProgID (`PopZip.ZipFile`), `Applications\PopZip.exe`, `OpenWithProgids`, `RegisteredApplications`, and `Uninstall\PopZip`.
- `uninstall.ps1` / `uninstall.cmd` — Cleanly removes all HKCU keys and `%LOCALAPPDATA%\PopZip`.
- `test/run-tests.ps1` — Compiles `PopZip.exe` and exercises extraction layout rules, `__MACOSX` stripping, collision renaming, Unicode paths, Zip Slip safety, fake-encrypted zip rejection, and install/uninstall roundtrips.

## Constraints

- **C# 5 only** in `src/PopZip.cs` (no string interpolation `$"..."`, no `?.`, no `out var`, no `nameof`, no expression-bodied members, no `using var`).
- **Pure ASCII** in `.ps1` and `.cmd` files so Windows PowerShell 5.1 never hits UTF-8 without BOM encoding bugs.
- **No `UserChoice` edits** — Windows 11 UCPD protects `FileExts\.zip\UserChoice`; users pick PopZip once via **Open with -> Always**.

## Running tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\test\run-tests.ps1
```

## Open questions

- Future enhancement: optional 7-Zip fallback engine for `.rar` / `.7z` / password-protected archives.
