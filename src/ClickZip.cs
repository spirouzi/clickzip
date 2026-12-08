using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

[assembly: TargetFramework(".NETFramework,Version=v4.7.2")]

namespace ClickZip
{
    internal static class Program
    {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

        [STAThread]
        private static int Main(string[] args)
        {
            EnableLongPaths();

            bool noUi = false;
            List<string> zipPaths = new List<string>();

            for (int i = 0; i < args.Length; i++)
            {
                string arg = args[i];
                if (string.Equals(arg, "--no-ui", StringComparison.OrdinalIgnoreCase))
                {
                    noUi = true;
                }
                else if (!string.IsNullOrWhiteSpace(arg))
                {
                    zipPaths.Add(arg);
                }
            }

            if (!noUi)
            {
                InitDpiAndVisualStyles();
            }

            if (zipPaths.Count == 0)
            {
                if (noUi)
                {
                    Console.Error.WriteLine("Usage: ClickZip.exe [--no-ui] <archive.zip> [...]");
                    return 2;
                }

                MessageBox.Show(
                    "ClickZip is installed and ready.\n\n" +
                    "To extract .zip files by double-clicking:\n" +
                    "1. Right-click any .zip file\n" +
                    "2. Click Open with -> Choose another app\n" +
                    "3. Select ClickZip and click Always",
                    "ClickZip",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Information);
                return 0;
            }

            if (noUi)
            {
                return RunHeadless(zipPaths);
            }

            return RunWithProgressUi(zipPaths);
        }

        private static void EnableLongPaths()
        {
            try
            {
                Type appContextType = Type.GetType("System.AppContext", false);
                if (appContextType == null)
                {
                    return;
                }

                MethodInfo setSwitch = appContextType.GetMethod(
                    "SetSwitch",
                    new Type[] { typeof(string), typeof(bool) });
                if (setSwitch == null)
                {
                    return;
                }

                setSwitch.Invoke(null, new object[] { "Switch.System.IO.UseLegacyPathHandling", false });
                setSwitch.Invoke(null, new object[] { "Switch.System.IO.BlockLongPaths", false });
            }
            catch
            {
                // Older .NET 4.x builds do not expose these AppContext switches.
            }
        }

        private static void InitDpiAndVisualStyles()
        {
            try
            {
                // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
                SetProcessDpiAwarenessContext(new IntPtr(-4));
            }
            catch
            {
                try
                {
                    SetProcessDPIAware();
                }
                catch
                {
                }
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
        }

        private static int RunHeadless(List<string> zipPaths)
        {
            ExtractionProgress progress = new ExtractionProgress();
            try
            {
                for (int i = 0; i < zipPaths.Count; i++)
                {
                    ZipExtractor.Extract(zipPaths[i], progress);
                }
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine(FormatFriendlyError(ex));
                return 1;
            }
        }

        private static int RunWithProgressUi(List<string> zipPaths)
        {
            ExtractionProgress progress = new ExtractionProgress();
            ManualResetEvent doneEvent = new ManualResetEvent(false);
            Exception workerError = null;
            bool wasCancelled = false;

            Thread worker = new Thread(delegate()
            {
                try
                {
                    for (int i = 0; i < zipPaths.Count; i++)
                    {
                        if (progress.IsCancelled)
                        {
                            break;
                        }
                        ZipExtractor.Extract(zipPaths[i], progress);
                    }
                }
                catch (OperationCanceledException)
                {
                    wasCancelled = true;
                }
                catch (Exception ex)
                {
                    workerError = ex;
                }
                finally
                {
                    progress.MarkCompleted();
                    doneEvent.Set();
                }
            });

            worker.IsBackground = true;
            worker.Start();

            // Skip creating any window if extraction completes within 350ms.
            if (!doneEvent.WaitOne(350) && !progress.IsCompleted)
            {
                using (ProgressForm form = new ProgressForm(progress, Path.GetFileName(zipPaths[0])))
                {
                    Application.Run(form);
                }
                doneEvent.WaitOne();
            }

            if (wasCancelled || progress.IsCancelled)
            {
                return 0;
            }

            if (workerError != null)
            {
                MessageBox.Show(
                    FormatFriendlyError(workerError),
                    "ClickZip",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Warning);
                return 1;
            }

            return 0;
        }

        private static string FormatFriendlyError(Exception ex)
        {
            if (ex is ClickZipUserException)
            {
                return ex.Message;
            }
            if (ex is PathTooLongException)
            {
                return "A path inside this zip file is too long for Windows to extract here. Try moving the .zip to a shorter folder path (like C:\\Temp) and double-clicking again.";
            }
            if (ex is UnauthorizedAccessException)
            {
                return "Windows blocked access to this folder. Try moving the .zip file to Downloads or Desktop and double-clicking again.";
            }
            return "Could not extract this archive: " + ex.Message;
        }
    }

    internal sealed class ClickZipUserException : Exception
    {
        public ClickZipUserException(string message) : base(message)
        {
        }
    }

    internal sealed class ExtractionProgress
    {
        private readonly object syncLock = new object();
        private volatile bool cancelled;
        private volatile bool completed;
        private string currentArchiveName = "";
        private long totalBytes;
        private long processedBytes;
        private int totalItems;
        private int processedItems;

        public bool IsCancelled
        {
            get { return cancelled; }
        }

        public bool IsCompleted
        {
            get { return completed; }
        }

        public void RequestCancel()
        {
            cancelled = true;
        }

        public void MarkCompleted()
        {
            completed = true;
        }

        public void BeginArchive(string archiveName, int itemCount, long byteCount)
        {
            lock (syncLock)
            {
                currentArchiveName = archiveName ?? "";
                totalItems = itemCount;
                processedItems = 0;
                totalBytes = byteCount;
                processedBytes = 0;
            }
        }

        public void AddProcessedBytes(long bytes)
        {
            if (bytes <= 0)
            {
                return;
            }
            lock (syncLock)
            {
                processedBytes += bytes;
            }
        }

        public void IncrementProcessedItems()
        {
            lock (syncLock)
            {
                processedItems++;
            }
        }

        public void ThrowIfCancelled()
        {
            if (cancelled)
            {
                throw new OperationCanceledException();
            }
        }

        public void Snapshot(out string archiveName, out int permille, out int doneItems, out int allItems)
        {
            lock (syncLock)
            {
                archiveName = currentArchiveName;
                doneItems = processedItems;
                allItems = totalItems;

                if (totalBytes > 0)
                {
                    long scaled = (processedBytes * 1000L) / totalBytes;
                    if (scaled < 0) scaled = 0;
                    if (scaled > 1000) scaled = 1000;
                    permille = (int)scaled;
                }
                else if (totalItems > 0)
                {
                    long scaled = ((long)processedItems * 1000L) / totalItems;
                    if (scaled < 0) scaled = 0;
                    if (scaled > 1000) scaled = 1000;
                    permille = (int)scaled;
                }
                else
                {
                    permille = 0;
                }
            }
        }
    }

    internal sealed class ProgressForm : Form
    {
        private readonly ExtractionProgress progress;
        private readonly Label titleLabel;
        private readonly ProgressBar progressBar;
        private readonly Label statusLabel;
        private readonly Button cancelButton;
        private readonly System.Windows.Forms.Timer pollTimer;
        private readonly Icon appIcon;

        public ProgressForm(ExtractionProgress progressState, string initialName)
        {
            progress = progressState;

            SuspendLayout();

            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = SystemFonts.MessageBoxFont;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = true;
            StartPosition = FormStartPosition.CenterScreen;
            Text = "ClickZip";
            ClientSize = new Size(376, 114);

            try
            {
                appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                if (appIcon != null)
                {
                    Icon = appIcon;
                }
            }
            catch
            {
            }

            titleLabel = new Label();
            titleLabel.AutoEllipsis = true;
            titleLabel.Location = new Point(16, 14);
            titleLabel.Size = new Size(344, 20);
            titleLabel.Text = "Extracting \"" + (initialName ?? "") + "\"...";

            progressBar = new ProgressBar();
            progressBar.Location = new Point(16, 40);
            progressBar.Size = new Size(344, 20);
            progressBar.Minimum = 0;
            progressBar.Maximum = 1000;
            progressBar.Style = ProgressBarStyle.Continuous;

            statusLabel = new Label();
            statusLabel.AutoEllipsis = true;
            statusLabel.Location = new Point(16, 75);
            statusLabel.Size = new Size(244, 20);
            statusLabel.Text = "Preparing...";

            cancelButton = new Button();
            cancelButton.Location = new Point(276, 70);
            cancelButton.Size = new Size(84, 28);
            cancelButton.Text = "Cancel";
            cancelButton.Click += delegate(object sender, EventArgs e)
            {
                RequestCancel();
            };

            Controls.Add(titleLabel);
            Controls.Add(progressBar);
            Controls.Add(statusLabel);
            Controls.Add(cancelButton);
            CancelButton = cancelButton;

            FormClosing += delegate(object sender, FormClosingEventArgs e)
            {
                if (!progress.IsCompleted)
                {
                    RequestCancel();
                }
            };

            pollTimer = new System.Windows.Forms.Timer();
            pollTimer.Interval = 50;
            pollTimer.Tick += delegate(object sender, EventArgs e)
            {
                RefreshUi();
            };

            Shown += delegate(object sender, EventArgs e)
            {
                RefreshUi();
                pollTimer.Start();
            };

            ResumeLayout(false);
        }

        private void RequestCancel()
        {
            progress.RequestCancel();
            cancelButton.Enabled = false;
            cancelButton.Text = "Cancelling...";
            statusLabel.Text = "Cancelling...";
        }

        private void RefreshUi()
        {
            if (progress.IsCompleted)
            {
                pollTimer.Stop();
                Close();
                return;
            }

            if (progress.IsCancelled)
            {
                return;
            }

            string archiveName;
            int permille;
            int doneItems;
            int allItems;
            progress.Snapshot(out archiveName, out permille, out doneItems, out allItems);

            if (!string.IsNullOrEmpty(archiveName))
            {
                string wantedTitle = "Extracting \"" + archiveName + "\"...";
                if (titleLabel.Text != wantedTitle)
                {
                    titleLabel.Text = wantedTitle;
                }
            }

            if (progressBar.Value != permille)
            {
                progressBar.Value = permille;
            }

            if (allItems > 0)
            {
                statusLabel.Text = string.Format("{0} of {1} items", doneItems, allItems);
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (pollTimer != null)
                {
                    pollTimer.Dispose();
                }
                if (appIcon != null)
                {
                    appIcon.Dispose();
                }
            }
            base.Dispose(disposing);
        }
    }

    internal static class ZipExtractor
    {
        private const uint GENERIC_READ = 0x80000000;
        private const uint GENERIC_WRITE = 0x40000000;
        private const uint FILE_SHARE_READ = 1;
        private const uint OPEN_EXISTING = 3;
        private const uint CREATE_ALWAYS = 2;
        private const uint FILE_ATTRIBUTE_NORMAL = 0x80;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        private enum ExtractLayout
        {
            Empty,
            SingleFile,
            SingleFolder,
            MultipleItems
        }

        private sealed class ParsedEntry
        {
            public ZipArchiveEntry Entry;
            public string[] SanitizedSegments;
            public bool IsDirectory;
        }

        private static readonly char[] InvalidFileNameChars = Path.GetInvalidFileNameChars();
        private static readonly HashSet<string> ReservedDeviceNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        };

        public static string Extract(string zipPath, ExtractionProgress progress)
        {
            string fullZipPath = Path.GetFullPath(zipPath);
            string extZipPath = ToExtendedPath(fullZipPath);
            if (!File.Exists(extZipPath))
            {
                throw new ClickZipUserException("Could not find the zip file.");
            }

            string parentDir = Path.GetDirectoryName(fullZipPath);
            if (string.IsNullOrEmpty(parentDir))
            {
                parentDir = Directory.GetCurrentDirectory();
            }

            string rawStem = Path.GetFileNameWithoutExtension(fullZipPath);
            string zipStem = SanitizeSegment(rawStem, "Archive");

            byte[] zoneBytes = ReadZoneIdentifier(fullZipPath);
            string stagingDir = Path.Combine(parentDir, ".clickzip-tmp-" + Guid.NewGuid().ToString("N"));

            try
            {
                using (ZipArchive archive = OpenZipRead(fullZipPath))
                {
                    List<ParsedEntry> meaningful = new List<ParsedEntry>();
                    HashSet<string> distinctTop = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    long totalBytes = 0;

                    foreach (ZipArchiveEntry entry in archive.Entries)
                    {
                        string rawName = entry.FullName ?? "";
                        if (rawName.StartsWith("\\\\") || rawName.StartsWith("//"))
                        {
                            throw new InvalidDataException("Archive contains an unsafe file path.");
                        }

                        string normalized = rawName.Replace('\\', '/').TrimStart('/');
                        if (normalized.Length == 0)
                        {
                            continue;
                        }

                        bool isDir = normalized.EndsWith("/");
                        string[] rawSegments = normalized.Split(new char[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
                        if (rawSegments.Length == 0)
                        {
                            continue;
                        }

                        if (HasUnsafePath(rawName, normalized, rawSegments))
                        {
                            throw new InvalidDataException("Archive contains an unsafe file path.");
                        }

                        List<string> logicalList = new List<string>();
                        for (int s = 0; s < rawSegments.Length; s++)
                        {
                            if (rawSegments[s] != ".")
                            {
                                logicalList.Add(rawSegments[s]);
                            }
                        }

                        if (logicalList.Count == 0)
                        {
                            continue;
                        }

                        string[] logicalSegments = logicalList.ToArray();
                        string logicalJoined = string.Join("/", logicalSegments);
                        if (IsMacMetadata(logicalJoined, logicalSegments))
                        {
                            continue;
                        }

                        string[] sanitizedSegments = new string[logicalSegments.Length];
                        for (int s = 0; s < logicalSegments.Length; s++)
                        {
                            sanitizedSegments[s] = SanitizeSegment(logicalSegments[s], "item");
                        }

                        ParsedEntry parsed = new ParsedEntry();
                        parsed.Entry = entry;
                        parsed.SanitizedSegments = sanitizedSegments;
                        parsed.IsDirectory = isDir;
                        meaningful.Add(parsed);

                        distinctTop.Add(sanitizedSegments[0]);

                        if (!isDir)
                        {
                            totalBytes += Math.Max(0L, entry.Length);
                        }
                    }

                    progress.BeginArchive(Path.GetFileName(fullZipPath), meaningful.Count, totalBytes);
                    progress.ThrowIfCancelled();

                    if (IsZipEncrypted(fullZipPath, false))
                    {
                        throw new ClickZipUserException(
                            "This zip file is password-protected. ClickZip only extracts regular .zip files - right-click it and use Open with -> Windows Explorer or 7-Zip.");
                    }

                    ExtractLayout layout = DetermineLayout(meaningful, distinctTop);

                    if (layout == ExtractLayout.Empty)
                    {
                        string emptyTarget = GetUniquePath(parentDir, zipStem, false);
                        Directory.CreateDirectory(ToExtendedPath(emptyTarget));
                        return emptyTarget;
                    }

                    string extStagingDir = ToExtendedPath(stagingDir);
                    Directory.CreateDirectory(extStagingDir);
                    try
                    {
                        File.SetAttributes(extStagingDir, FileAttributes.Hidden);
                    }
                    catch
                    {
                    }

                    string extractBaseDir = (layout == ExtractLayout.MultipleItems)
                        ? Path.Combine(stagingDir, "content")
                        : stagingDir;
                    Directory.CreateDirectory(ToExtendedPath(extractBaseDir));

                    string extractRootWithSep = EnsureTrailingSeparator(Path.GetFullPath(extractBaseDir));
                    byte[] buffer = new byte[81920];

                    for (int i = 0; i < meaningful.Count; i++)
                    {
                        progress.ThrowIfCancelled();
                        ParsedEntry item = meaningful[i];

                        string destPath = BuildSafeDestination(extractBaseDir, extractRootWithSep, item.SanitizedSegments);

                        if (item.IsDirectory)
                        {
                            Directory.CreateDirectory(ToExtendedPath(destPath));
                        }
                        else
                        {
                            string destParent = Path.GetDirectoryName(destPath);
                            if (!string.IsNullOrEmpty(destParent))
                            {
                                Directory.CreateDirectory(ToExtendedPath(destParent));
                            }

                            if (PathOccupied(destPath))
                            {
                                string baseParent = string.IsNullOrEmpty(destParent) ? extractBaseDir : destParent;
                                destPath = GetUniquePath(baseParent, Path.GetFileName(destPath), true);
                            }

                            ExtractSingleEntry(item.Entry, destPath, fullZipPath, zoneBytes, buffer, progress);
                        }

                        progress.IncrementProcessedItems();
                    }

                    progress.ThrowIfCancelled();

                    if (layout == ExtractLayout.SingleFile)
                    {
                        string fileName = meaningful[0].SanitizedSegments[0];
                        string stagedFile = Path.Combine(extractBaseDir, fileName);
                        return MoveFileToUnique(stagedFile, parentDir, fileName);
                    }

                    if (layout == ExtractLayout.SingleFolder)
                    {
                        string topFolderName = meaningful[0].SanitizedSegments[0];
                        string stagedFolder = Path.Combine(extractBaseDir, topFolderName);
                        string extStagedFolder = ToExtendedPath(stagedFolder);
                        if (Directory.Exists(extStagedFolder))
                        {
                            return MoveDirectoryToUnique(stagedFolder, parentDir, topFolderName);
                        }
                        if (File.Exists(extStagedFolder))
                        {
                            return MoveFileToUnique(stagedFolder, parentDir, topFolderName);
                        }
                        string fallbackDir = GetUniquePath(parentDir, topFolderName, false);
                        Directory.CreateDirectory(ToExtendedPath(fallbackDir));
                        return fallbackDir;
                    }

                    return MoveDirectoryToUnique(extractBaseDir, parentDir, zipStem);
                }
            }
            finally
            {
                CleanupDirectory(stagingDir);
            }
        }

        private static ZipArchive OpenZipRead(string fullZipPath)
        {
            string extZipPath = ToExtendedPath(fullZipPath);
            FileStream fs = new FileStream(extZipPath, FileMode.Open, FileAccess.Read, FileShare.Read);
            try
            {
                ZipArchive strictUtf8 = new ZipArchive(fs, ZipArchiveMode.Read, false, new UTF8Encoding(false, true));
                int unusedCount = strictUtf8.Entries.Count;
                return strictUtf8;
            }
            catch (Exception ex)
            {
                fs.Dispose();
                if (IsDecoderFallback(ex))
                {
                    FileStream oemFs = new FileStream(extZipPath, FileMode.Open, FileAccess.Read, FileShare.Read);
                    try
                    {
                        int oemCodePage = CultureInfo.CurrentCulture.TextInfo.OEMCodePage;
                        return new ZipArchive(oemFs, ZipArchiveMode.Read, false, Encoding.GetEncoding(oemCodePage));
                    }
                    catch
                    {
                        oemFs.Dispose();
                        throw;
                    }
                }
                throw;
            }
        }

        private static bool IsDecoderFallback(Exception ex)
        {
            Exception current = ex;
            while (current != null)
            {
                if (current is DecoderFallbackException)
                {
                    return true;
                }
                current = current.InnerException;
            }
            return false;
        }

        private static ExtractLayout DetermineLayout(List<ParsedEntry> meaningful, HashSet<string> distinctTop)
        {
            if (meaningful.Count == 0)
            {
                return ExtractLayout.Empty;
            }

            if (meaningful.Count == 1 && !meaningful[0].IsDirectory && meaningful[0].SanitizedSegments.Length == 1)
            {
                return ExtractLayout.SingleFile;
            }

            if (distinctTop.Count == 1 && HasFolderStructure(meaningful))
            {
                return ExtractLayout.SingleFolder;
            }

            return ExtractLayout.MultipleItems;
        }

        private static bool HasFolderStructure(List<ParsedEntry> meaningful)
        {
            for (int i = 0; i < meaningful.Count; i++)
            {
                if (meaningful[i].IsDirectory || meaningful[i].SanitizedSegments.Length > 1)
                {
                    return true;
                }
            }
            return false;
        }

        private static bool IsMacMetadata(string normalized, string[] segments)
        {
            if (segments.Length == 0)
            {
                return true;
            }
            if (string.Equals(segments[0], "__MACOSX", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            if (string.Equals(normalized, ".DS_Store", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            return false;
        }

        private static bool HasUnsafePath(string rawName, string normalized, string[] segments)
        {
            if (Path.IsPathRooted(normalized))
            {
                return true;
            }

            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i];
                if (seg == ".." || seg.IndexOf(':') >= 0)
                {
                    return true;
                }
            }

            // Catch drive prefixes even if written before normalization changes separators.
            if (rawName.Length >= 2 && rawName[1] == ':' && char.IsLetter(rawName[0]))
            {
                return true;
            }

            return false;
        }

        private static string BuildSafeDestination(string rootDir, string rootWithSep, string[] sanitizedSegments)
        {
            string current = rootDir;
            for (int i = 0; i < sanitizedSegments.Length; i++)
            {
                current = Path.Combine(current, sanitizedSegments[i]);
            }

            string fullDest = Path.GetFullPath(current);
            if (!fullDest.StartsWith(rootWithSep, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("Unsafe archive path detected.");
            }

            return fullDest;
        }

        private static void ExtractSingleEntry(
            ZipArchiveEntry entry,
            string destPath,
            string fullZipPath,
            byte[] zoneBytes,
            byte[] buffer,
            ExtractionProgress progress)
        {
            string extDestPath = ToExtendedPath(destPath);
            try
            {
                using (Stream input = entry.Open())
                using (FileStream output = new FileStream(extDestPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    int read;
                    while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
                    {
                        progress.ThrowIfCancelled();
                        output.Write(buffer, 0, read);
                        progress.AddProcessedBytes(read);
                    }
                }
            }
            catch (InvalidDataException)
            {
                if (IsZipEncrypted(fullZipPath, true))
                {
                    throw new ClickZipUserException(
                        "This zip file is password-protected. ClickZip only extracts regular .zip files - right-click it and use Open with -> Windows Explorer or 7-Zip.");
                }
                throw;
            }
            catch (NotSupportedException)
            {
                if (IsZipEncrypted(fullZipPath, true))
                {
                    throw new ClickZipUserException(
                        "This zip file is password-protected. ClickZip only extracts regular .zip files - right-click it and use Open with -> Windows Explorer or 7-Zip.");
                }
                throw;
            }

            WriteZoneIdentifier(destPath, zoneBytes);

            try
            {
                DateTimeOffset modified = entry.LastWriteTime;
                if (modified.Year >= 1980 && modified.Year <= 2100)
                {
                    File.SetLastWriteTime(extDestPath, modified.LocalDateTime);
                }
            }
            catch
            {
                // Ignore invalid timestamps inside archives.
            }
        }

        private static byte[] ReadZoneIdentifier(string fullZipPath)
        {
            try
            {
                string adsPath = ToExtendedPath(fullZipPath) + ":Zone.Identifier";
                SafeFileHandle handle = CreateFileW(
                    adsPath,
                    GENERIC_READ,
                    FILE_SHARE_READ,
                    IntPtr.Zero,
                    OPEN_EXISTING,
                    FILE_ATTRIBUTE_NORMAL,
                    IntPtr.Zero);

                if (handle == null || handle.IsInvalid)
                {
                    if (handle != null) handle.Dispose();
                    return null;
                }

                using (FileStream fs = new FileStream(handle, FileAccess.Read))
                {
                    int maxLen = 65536;
                    byte[] data = new byte[maxLen];
                    int total = 0;
                    while (total < maxLen)
                    {
                        int read = fs.Read(data, total, maxLen - total);
                        if (read <= 0)
                        {
                            break;
                        }
                        total += read;
                    }
                    if (total == 0)
                    {
                        return null;
                    }
                    byte[] trimmed = new byte[total];
                    Buffer.BlockCopy(data, 0, trimmed, 0, total);
                    return trimmed;
                }
            }
            catch
            {
                return null;
            }
        }

        private static void WriteZoneIdentifier(string destPath, byte[] zoneBytes)
        {
            if (zoneBytes == null || zoneBytes.Length == 0)
            {
                return;
            }

            try
            {
                string adsPath = ToExtendedPath(destPath) + ":Zone.Identifier";
                SafeFileHandle handle = CreateFileW(
                    adsPath,
                    GENERIC_WRITE,
                    0,
                    IntPtr.Zero,
                    CREATE_ALWAYS,
                    FILE_ATTRIBUTE_NORMAL,
                    IntPtr.Zero);

                if (handle == null || handle.IsInvalid)
                {
                    if (handle != null) handle.Dispose();
                    return;
                }

                using (FileStream fs = new FileStream(handle, FileAccess.Write))
                {
                    fs.Write(zoneBytes, 0, zoneBytes.Length);
                }
            }
            catch
            {
                // Filesystems without Alternate Data Streams (e.g. FAT32/exFAT) still extract normally.
            }
        }

        private static bool IsZipEncrypted(string fullZipPath, bool checkLocalHeaders)
        {
            try
            {
                using (FileStream fs = new FileStream(ToExtendedPath(fullZipPath), FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    long len = fs.Length;
                    if (len < 22)
                    {
                        return false;
                    }

                    int tailSize = (int)Math.Min(len, 65557L);
                    byte[] tail = new byte[tailSize];
                    fs.Position = len - tailSize;
                    ReadFully(fs, tail, 0, tailSize);

                    long cdOffset = -1;
                    int cdSize = 0;

                    for (int i = tailSize - 22; i >= 0; i--)
                    {
                        if (tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06)
                        {
                            int commentLen = BitConverter.ToUInt16(tail, i + 20);
                            if (i + 22 + commentLen == tailSize)
                            {
                                uint size32 = BitConverter.ToUInt32(tail, i + 12);
                                uint offset32 = BitConverter.ToUInt32(tail, i + 16);
                                if (offset32 != 0xFFFFFFFFu && size32 != 0xFFFFFFFFu)
                                {
                                    cdOffset = offset32;
                                    cdSize = (int)Math.Min(size32, 16L * 1024L * 1024L);
                                }
                                break;
                            }
                        }
                    }

                    if (cdOffset >= 0 && cdOffset + 46 <= len)
                    {
                        int toRead = (int)Math.Min((long)cdSize, len - cdOffset);
                        byte[] cd = new byte[toRead];
                        fs.Position = cdOffset;
                        ReadFully(fs, cd, 0, toRead);

                        int pos = 0;
                        while (pos + 46 <= cd.Length)
                        {
                            if (cd[pos] != 0x50 || cd[pos + 1] != 0x4B || cd[pos + 2] != 0x01 || cd[pos + 3] != 0x02)
                            {
                                break;
                            }

                            ushort flags = BitConverter.ToUInt16(cd, pos + 8);
                            ushort method = BitConverter.ToUInt16(cd, pos + 10);
                            if ((flags & 0x0001) != 0 || method == 99)
                            {
                                return true;
                            }

                            if (checkLocalHeaders)
                            {
                                uint localOffset = BitConverter.ToUInt32(cd, pos + 42);
                                if (localOffset != 0xFFFFFFFFu && (long)localOffset + 30 <= len)
                                {
                                    byte[] lh = new byte[30];
                                    fs.Position = localOffset;
                                    ReadFully(fs, lh, 0, 30);
                                    if (lh[0] == 0x50 && lh[1] == 0x4B && lh[2] == 0x03 && lh[3] == 0x04)
                                    {
                                        ushort lFlags = BitConverter.ToUInt16(lh, 6);
                                        ushort lMethod = BitConverter.ToUInt16(lh, 8);
                                        if ((lFlags & 0x0001) != 0 || lMethod == 99)
                                        {
                                            return true;
                                        }
                                    }
                                }
                            }

                            int nameLen = BitConverter.ToUInt16(cd, pos + 28);
                            int extraLen = BitConverter.ToUInt16(cd, pos + 30);
                            int entryCommentLen = BitConverter.ToUInt16(cd, pos + 32);
                            pos += 46 + nameLen + extraLen + entryCommentLen;
                        }
                    }

                    // Fallback: check the very first local file header at offset 0.
                    fs.Position = 0;
                    byte[] firstHeader = new byte[30];
                    if (len >= 30)
                    {
                        ReadFully(fs, firstHeader, 0, 30);
                        if (firstHeader[0] == 0x50 && firstHeader[1] == 0x4B && firstHeader[2] == 0x03 && firstHeader[3] == 0x04)
                        {
                            ushort lFlags = BitConverter.ToUInt16(firstHeader, 6);
                            ushort lMethod = BitConverter.ToUInt16(firstHeader, 8);
                            if ((lFlags & 0x0001) != 0 || lMethod == 99)
                            {
                                return true;
                            }
                        }
                    }
                }
            }
            catch
            {
            }

            return false;
        }

        private static void ReadFully(Stream stream, byte[] buffer, int offset, int count)
        {
            int total = 0;
            while (total < count)
            {
                int read = stream.Read(buffer, offset + total, count - total);
                if (read <= 0)
                {
                    break;
                }
                total += read;
            }
        }

        private static string SanitizeSegment(string segment, string fallback)
        {
            if (string.IsNullOrEmpty(segment))
            {
                return fallback;
            }

            char[] chars = segment.ToCharArray();
            for (int i = 0; i < chars.Length; i++)
            {
                char ch = chars[i];
                if (Array.IndexOf(InvalidFileNameChars, ch) >= 0)
                {
                    chars[i] = '_';
                }
            }

            string cleaned = new string(chars).TrimEnd(' ', '.');
            if (cleaned.Length == 0 || cleaned == "." || cleaned == "..")
            {
                return fallback;
            }

            string stem = Path.GetFileNameWithoutExtension(cleaned);
            if (ReservedDeviceNames.Contains(stem))
            {
                cleaned = "_" + cleaned;
            }

            return cleaned;
        }

        private static string GetUniquePath(string parentDir, string baseName, bool isFile)
        {
            string candidate = Path.Combine(parentDir, baseName);
            if (!PathOccupied(candidate))
            {
                return candidate;
            }

            if (!isFile)
            {
                int counter = 2;
                while (true)
                {
                    candidate = Path.Combine(parentDir, string.Format("{0} {1}", baseName, counter));
                    if (!PathOccupied(candidate))
                    {
                        return candidate;
                    }
                    counter++;
                }
            }

            string stem = Path.GetFileNameWithoutExtension(baseName);
            string ext = Path.GetExtension(baseName);
            bool dotfileOnly = string.IsNullOrEmpty(stem) && !string.IsNullOrEmpty(ext);

            int fileCounter = 2;
            while (true)
            {
                string nextName = dotfileOnly
                    ? string.Format("{0} {1}", baseName, fileCounter)
                    : string.Format("{0} {1}{2}", stem, fileCounter, ext);
                candidate = Path.Combine(parentDir, nextName);
                if (!PathOccupied(candidate))
                {
                    return candidate;
                }
                fileCounter++;
            }
        }

        private static bool PathOccupied(string path)
        {
            string ext = ToExtendedPath(path);
            return File.Exists(ext) || Directory.Exists(ext);
        }

        private static string ToExtendedPath(string path)
        {
            if (string.IsNullOrEmpty(path))
            {
                return path;
            }
            if (path.StartsWith("\\\\?\\", StringComparison.Ordinal))
            {
                return path;
            }

            string full = Path.GetFullPath(path);
            if (full.StartsWith("\\\\?\\", StringComparison.Ordinal))
            {
                return full;
            }
            if (full.StartsWith("\\\\", StringComparison.Ordinal))
            {
                return "\\\\?\\UNC\\" + full.Substring(2);
            }
            return "\\\\?\\" + full;
        }

        private static string MoveDirectoryToUnique(string sourceDir, string parentDir, string baseName)
        {
            string extSource = ToExtendedPath(sourceDir);
            for (int attempt = 0; attempt < 16; attempt++)
            {
                string target = GetUniquePath(parentDir, baseName, false);
                string extTarget = ToExtendedPath(target);
                try
                {
                    Directory.Move(extSource, extTarget);
                    return target;
                }
                catch (Exception ex)
                {
                    if (!IsRetryableMoveException(ex) || attempt == 15)
                    {
                        throw;
                    }
                    Thread.Sleep(Math.Min(500, 100 + (attempt * 50)));
                }
            }

            throw new IOException("Failed to place extracted folder.");
        }

        private static string MoveFileToUnique(string sourceFile, string parentDir, string baseName)
        {
            string extSource = ToExtendedPath(sourceFile);
            for (int attempt = 0; attempt < 16; attempt++)
            {
                string target = GetUniquePath(parentDir, baseName, true);
                string extTarget = ToExtendedPath(target);
                try
                {
                    File.Move(extSource, extTarget);
                    return target;
                }
                catch (Exception ex)
                {
                    if (!IsRetryableMoveException(ex) || attempt == 15)
                    {
                        throw;
                    }
                    Thread.Sleep(Math.Min(500, 100 + (attempt * 50)));
                }
            }

            throw new IOException("Failed to place extracted file.");
        }

        private static bool IsRetryableMoveException(Exception ex)
        {
            if (ex is UnauthorizedAccessException)
            {
                return true;
            }
            if (ex is PathTooLongException || ex is DirectoryNotFoundException || ex is FileNotFoundException)
            {
                return false;
            }

            IOException ioEx = ex as IOException;
            if (ioEx == null)
            {
                return false;
            }

            int hr = Marshal.GetHRForException(ioEx);
            return hr == unchecked((int)0x80070020)
                || hr == unchecked((int)0x80070021)
                || hr == unchecked((int)0x80070005)
                || hr == unchecked((int)0x800700B7)
                || hr == unchecked((int)0x80070050);
        }

        private static string EnsureTrailingSeparator(string path)
        {
            if (path.EndsWith("\\") || path.EndsWith("/"))
            {
                return path;
            }
            return path + Path.DirectorySeparatorChar;
        }

        private static void CleanupDirectory(string path)
        {
            if (string.IsNullOrEmpty(path))
            {
                return;
            }

            string ext = ToExtendedPath(path);
            if (!Directory.Exists(ext))
            {
                return;
            }

            for (int attempt = 0; attempt < 6; attempt++)
            {
                try
                {
                    Directory.Delete(ext, true);
                    return;
                }
                catch
                {
                    Thread.Sleep(100);
                }
            }
        }
    }
}
