<p><img src="assets/clickzip.svg" width="56" alt="ClickZip icon"></p>

# ClickZip

Double-click to unzip `.zip` files on Windows 10/11, just like macOS Archive Utility.

## What it does

- **Smart folder handling:** If a `.zip` already contains a single folder, it unpacks that folder directly with no double-nesting (`project/project`). If it contains multiple loose files, it wraps them into a folder named after the `.zip`. If it contains a single file, it places that file right next to the `.zip`.
- **Ignores Mac clutter:** Automatically skips hidden `__MACOSX` and root `.DS_Store` junk when deciding folder structure and unpacking.
- **Never overwrites:** If a folder or file with the same name already exists, it creates `name 2`, `name 3`, and so on.
- **Stays out of your way:** No ads, no wizard, no flashing terminal window — just a small progress bar with a Cancel button if a large zip takes more than a moment.
- **Keeps Windows safety tags:** Preserves Mark-of-the-Web (`Zone.Identifier`) on files extracted from downloaded zips, just like File Explorer does.
- **Regular `.zip` only:** Keeps things lightweight with zero background services or extra apps. Password-protected `.zip` files will prompt you to use Windows Explorer or 7-Zip.

## Install

### Option A: Download from GitHub (works for private or public repos)

1. Click **Code -> Download ZIP** on this repo page.
2. Right-click the downloaded `.zip`, click **Extract All...**, and open the extracted folder.
3. Double-click **`install.cmd`**. *(If Windows warns about running a downloaded script, click **More info -> Run anyway**.)*

### Option B: One-line PowerShell install (when the repo is public)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/spirouzi/clickzip/main/install.ps1 | iex"
```

### Make ClickZip the default for `.zip` files (one-time Windows step)

1. Right-click any `.zip` file in File Explorer.
2. Click **Open with -> Choose another app**.
3. Select **ClickZip** and click **Always**.

*(You can also set it anytime in **Windows Settings -> Apps -> Default apps -> ClickZip**.)*

## Uninstall

- Open **Windows Settings -> Apps -> Installed apps**, search for **ClickZip**, and click **Uninstall**, **or**
- Double-click **`uninstall.cmd`** in this repo.

To switch `.zip` files back to Windows' built-in viewer afterward, right-click any `.zip` -> **Open with -> Choose another app -> File Explorer -> Always**.

## Why it builds locally

Downloading a pre-built `.exe` from GitHub triggers a Windows Defender SmartScreen warning unless the binary is paid-code-signed every year. Instead, `install.cmd` compiles [`src/ClickZip.cs`](src/ClickZip.cs) locally on your PC using the `.NET Framework` compiler already built into Windows — so the compiled `ClickZip.exe` itself has no SmartScreen warning, needs no extra runtime downloads, and you can read the entire app in one file before running it.
