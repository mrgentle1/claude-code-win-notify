# taskbar-watch.ps1 — Single global watcher using WinEventHook (event-driven, no polling)
# Detects foreground window changes and auto-ACKs pending notifications.

$stateDir = "$env:LOCALAPPDATA\claude-notify"
$logFile  = "$stateDir\debug.log"
$lockFile = "$stateDir\watcher.lock"

function Write-Log($msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
    Add-Content $logFile "[$ts] WATCH $msg"
}

# Ensure state directory exists
if (-not (Test-Path $stateDir)) {
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
}

Write-Log "=== WATCHER START === PID=$PID"

# Verify pending files exist before proceeding
$pendingFiles = @(Get-ChildItem "$stateDir\pending-*.json" -ErrorAction SilentlyContinue)
if ($pendingFiles.Count -eq 0) {
    Write-Log "No pending files found, exiting immediately"
    exit
}
Write-Log "Found $($pendingFiles.Count) pending file(s)"

Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class WatcherEngine {

    // --- Win32 imports ---
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool FlashWindowEx(ref FLASHWINFO pwfi);

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);

    [DllImport("user32.dll")]
    static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hWnd);

    delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    // WinEventHook
    public delegate void WinEventDelegate(
        IntPtr hWinEventHook, uint eventType, IntPtr hwnd,
        int idObject, int idChild, uint dwEventThread, uint dwmsEventTime);

    [DllImport("user32.dll")]
    static extern IntPtr SetWinEventHook(
        uint eventMin, uint eventMax, IntPtr hmodWinEventProc,
        WinEventDelegate lpfnWinEventProc, uint idProcess, uint idThread, uint dwFlags);

    [DllImport("user32.dll")]
    static extern bool UnhookWinEvent(IntPtr hWinEventHook);

    // Message pump
    [StructLayout(LayoutKind.Sequential)]
    struct MSG {
        public IntPtr hwnd;
        public uint message;
        public IntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public int pt_x;
        public int pt_y;
    }

    [DllImport("user32.dll")]
    static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    static extern bool TranslateMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    static extern IntPtr DispatchMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    static extern void PostQuitMessage(int nExitCode);

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [StructLayout(LayoutKind.Sequential)]
    struct FLASHWINFO {
        public uint cbSize;
        public IntPtr hwnd;
        public uint dwFlags;
        public uint uCount;
        public uint dwTimeout;
    }

    [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
    class CTaskbarList {}

    [ComImport, Guid("EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ITaskbarList3 {
        void HrInit();
        void AddTab(IntPtr hwnd);
        void DeleteTab(IntPtr hwnd);
        void ActivateTab(IntPtr hwnd);
        void SetActiveAlt(IntPtr hwnd);
        void MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool fFullscreen);
        void SetProgressValue(IntPtr hwnd, ulong ullCompleted, ulong ullTotal);
        void SetProgressState(IntPtr hwnd, int tbpFlags);
        void RegisterTab(IntPtr hwnd, IntPtr hwndMDI);
        void UnregisterTab(IntPtr hwnd);
        void SetTabOrder(IntPtr hwnd, IntPtr hwndInsertBefore);
        void SetTabActive(IntPtr hwnd, IntPtr hwndMDI, uint dwReserved);
        void ThumbBarAddButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarUpdateButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarSetImageList(IntPtr hwnd, IntPtr himl);
        void SetOverlayIcon(IntPtr hwnd, IntPtr hIcon, [MarshalAs(UnmanagedType.LPWStr)] string pszDescription);
        void SetThumbnailTooltip(IntPtr hwnd, [MarshalAs(UnmanagedType.LPWStr)] string pszTip);
        void SetThumbnailClip(IntPtr hwnd, IntPtr prcClip);
    }

    // Constants
    const uint EVENT_SYSTEM_FOREGROUND = 0x0003;
    const uint WINEVENT_OUTOFCONTEXT   = 0x0000;

    static string _stateDir;
    static string _logFile;
    static long _initialFgHwnd;
    static bool _initialSkipUsed;
    // Must prevent GC of the delegate while the hook is alive
    static WinEventDelegate _winEventProc;

    static void Log(string msg) {
        try {
            string ts = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff");
            File.AppendAllText(_logFile, "[" + ts + "] WATCH " + msg + "\r\n");
        } catch {}
    }

    // --- Overlay helpers ---
    static IntPtr CreateDotIcon() {
        int size = 64;
        var bmp = new Bitmap(size, size);
        using (var g = Graphics.FromImage(bmp)) {
            g.SmoothingMode     = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode   = PixelOffsetMode.HighQuality;
            g.Clear(Color.Transparent);
            g.FillEllipse(new SolidBrush(Color.FromArgb(232, 0, 0)), 0, 0, size, size);
            int dotSize = 12;
            int offset = (size - dotSize) / 2;
            g.FillEllipse(Brushes.White, offset, offset, dotSize, dotSize);
        }
        return bmp.GetHicon();
    }

    static void SetDotOverlay(IntPtr hwnd) {
        IntPtr hIcon = CreateDotIcon();
        try {
            ITaskbarList3 tl3 = (ITaskbarList3)new CTaskbarList();
            tl3.HrInit();
            tl3.SetOverlayIcon(hwnd, hIcon, "Claude Code: pending notification");
        } finally {
            DestroyIcon(hIcon);
        }
    }

    static void ClearOverlay(IntPtr hwnd) {
        try {
            ITaskbarList3 tl3 = (ITaskbarList3)new CTaskbarList();
            tl3.HrInit();
            tl3.SetOverlayIcon(hwnd, IntPtr.Zero, "");
        } catch {}
    }

    static void StopFlash(IntPtr hwnd) {
        var fi = new FLASHWINFO();
        fi.cbSize  = (uint)Marshal.SizeOf(fi);
        fi.hwnd    = hwnd;
        fi.dwFlags = 0; // FLASHW_STOP
        FlashWindowEx(ref fi);
    }

    static IntPtr[] GetVisibleWindowsByProcessName(string processName) {
        var result = new List<IntPtr>();
        var pids = new HashSet<int>();
        foreach (var p in Process.GetProcessesByName(processName))
            pids.Add(p.Id);

        EnumWindows((hWnd, lParam) => {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (pids.Contains((int)pid) && IsWindowVisible(hWnd)) {
                int len = GetWindowTextLength(hWnd);
                if (len > 0) result.Add(hWnd);
            }
            return true;
        }, IntPtr.Zero);
        return result.ToArray();
    }

    // --- Foreground event handler ---
    static void OnForegroundChange(
        IntPtr hWinEventHook, uint eventType, IntPtr hwnd,
        int idObject, int idChild, uint dwEventThread, uint dwmsEventTime)
    {
        if (hwnd == IntPtr.Zero) return;

        // Skip the first foreground event that matches the initial foreground HWND.
        // This filters out the spurious event caused by PowerShell processes
        // finishing and returning focus to the original window.
        // Only one skip — all subsequent events (including toast clicks) are processed.
        if (!_initialSkipUsed && hwnd.ToInt64() == _initialFgHwnd) {
            _initialSkipUsed = true;
            Log("Initial fg skip: HWND=" + hwnd.ToInt64() + " (same as startup fg, skipping once)");
            return;
        }
        _initialSkipUsed = true; // any non-matching event also consumes the skip

        long hwndVal = hwnd.ToInt64();
        string hwndSuffix = "-" + hwndVal.ToString() + ".json";

        try {
            // Find pending files matching this HWND
            string[] allPending = Directory.GetFiles(_stateDir, "pending-*.json");
            var matchedFiles = new List<string>();
            var matchedGroupKeys = new HashSet<string>();
            var matchedProcessNames = new HashSet<string>();

            foreach (string f in allPending) {
                string name = Path.GetFileName(f);
                if (name.EndsWith(hwndSuffix)) {
                    matchedFiles.Add(f);
                    try {
                        string content = File.ReadAllText(f);
                        string gk = ExtractJsonValue(content, "GroupKey");
                        string pn = ExtractJsonValue(content, "ProcessName");
                        if (!string.IsNullOrEmpty(gk)) matchedGroupKeys.Add(gk);
                        if (!string.IsNullOrEmpty(pn)) matchedProcessNames.Add(pn);
                    } catch {}
                }
            }

            if (matchedFiles.Count == 0) return;

            Log("Foreground HWND=" + hwndVal + " matched " + matchedFiles.Count + " pending file(s)");

            // Delete matched pending files
            foreach (string f in matchedFiles) {
                try { File.Delete(f); } catch {}
            }

            // Stop flash on this HWND
            StopFlash(hwnd);

            // For each matched GroupKey, check if any pending files remain
            foreach (string groupKey in matchedGroupKeys) {
                string[] remaining = Directory.GetFiles(_stateDir, "pending-" + groupKey + "-*.json");
                if (remaining.Length == 0) {
                    foreach (string pn in matchedProcessNames) {
                        IntPtr[] windows = GetVisibleWindowsByProcessName(pn);
                        foreach (IntPtr w in windows) {
                            ClearOverlay(w);
                            StopFlash(w);
                        }
                        Log("Cleared overlay for ProcessName=" + pn + " (GroupKey=" + groupKey + " fully ACK'd)");
                    }
                }
            }

            // Cleanup stale files (HWND no longer valid)
            allPending = Directory.GetFiles(_stateDir, "pending-*.json");
            foreach (string f in allPending) {
                string name = Path.GetFileName(f);
                int lastDash = name.LastIndexOf('-');
                if (lastDash > 0) {
                    string hwndPart = name.Substring(lastDash + 1).Replace(".json", "");
                    long staleHwnd;
                    if (long.TryParse(hwndPart, out staleHwnd)) {
                        if (!IsWindow(new IntPtr(staleHwnd))) {
                            Log("Removing stale pending file (HWND invalid): " + name);
                            try { File.Delete(f); } catch {}
                        }
                    }
                }
            }

            // Check if zero pending files remain
            allPending = Directory.GetFiles(_stateDir, "pending-*.json");
            if (allPending.Length == 0) {
                Log("No pending files remain, posting quit message");
                PostQuitMessage(0);
            }
        } catch (Exception ex) {
            Log("ERROR in OnForegroundChange: " + ex.Message);
        }
    }

    static string ExtractJsonValue(string json, string key) {
        string pattern = "\"" + key + "\"";
        int idx = json.IndexOf(pattern);
        if (idx < 0) return null;
        int colonIdx = json.IndexOf(':', idx + pattern.Length);
        if (colonIdx < 0) return null;
        int startQuote = json.IndexOf('"', colonIdx + 1);
        if (startQuote < 0) return null;
        int endQuote = json.IndexOf('"', startQuote + 1);
        if (endQuote < 0) return null;
        return json.Substring(startQuote + 1, endQuote - startQuote - 1);
    }

    public static void Run(string stateDir, string logFile) {
        _stateDir = stateDir;
        _logFile = logFile;
        _initialFgHwnd = GetForegroundWindow().ToInt64();
        _initialSkipUsed = false;
        Log("Initial foreground HWND=" + _initialFgHwnd);

        // Keep delegate alive for the duration of the hook
        _winEventProc = new WinEventDelegate(OnForegroundChange);

        IntPtr hook = SetWinEventHook(
            EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND,
            IntPtr.Zero, _winEventProc,
            0, 0, WINEVENT_OUTOFCONTEXT);

        if (hook == IntPtr.Zero) {
            Log("ERROR: SetWinEventHook failed");
            return;
        }

        Log("WinEventHook installed, entering message pump");

        // Message pump
        MSG msg;
        while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0) {
            TranslateMessage(ref msg);
            DispatchMessage(ref msg);
        }

        UnhookWinEvent(hook);
        Log("WinEventHook uninstalled, message pump exited");
    }
}
"@ -ReferencedAssemblies "System.Drawing"

# --- Single-instance enforcement via named mutex ---
$mutexName = "Local\ClaudeNotifyWatcher"
$createdNew = $false
try {
    $mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$createdNew)
} catch {
    Write-Log "Mutex creation failed: $_"
    exit
}

if (-not $createdNew) {
    Write-Log "Another watcher instance holds the mutex, exiting"
    exit
}

Write-Log "Mutex acquired, this is the sole watcher instance"

# Write lock file with PID
Set-Content $lockFile $PID

try {
    # Run the event-driven watcher engine
    [WatcherEngine]::Run($stateDir, $logFile)
} finally {
    # Cleanup on exit
    Write-Log "Cleaning up..."
    if (Test-Path $lockFile) { Remove-Item $lockFile -Force }
    try { $mutex.ReleaseMutex() } catch {}
    try { $mutex.Dispose() } catch {}
    Write-Log "=== WATCHER EXIT ==="
}
