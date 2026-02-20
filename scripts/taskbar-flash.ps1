param(
    [string]$GroupKey = "",
    [string]$ProcessName = "",
    [string]$Token = ""
)

$stateDir = "$env:LOCALAPPDATA\claude-notify"
$logFile  = "$stateDir\debug.log"

# Ensure state directory exists
if (-not (Test-Path $stateDir)) {
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
}

function Write-Log($msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
    Add-Content $logFile "[$ts] FLASH $msg"
}

Write-Log "=== START === GroupKey=$GroupKey ProcessName=$ProcessName Token=$Token"

# Default GroupKey to ProcessName
if (-not $GroupKey) { $GroupKey = $ProcessName }
if (-not $GroupKey) { $GroupKey = "Unknown" }

Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text;

public class NotifyHelper {

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool FlashWindowEx(ref FLASHWINFO pwfi);

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr hWnd);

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

    public static void SetDotOverlay(IntPtr hwnd) {
        IntPtr hIcon = CreateDotIcon();
        try {
            ITaskbarList3 tl3 = (ITaskbarList3)new CTaskbarList();
            tl3.HrInit();
            tl3.SetOverlayIcon(hwnd, hIcon, "Claude Code: pending notification");
        } finally {
            DestroyIcon(hIcon);
        }
    }

    public static void ClearOverlay(IntPtr hwnd) {
        try {
            ITaskbarList3 tl3 = (ITaskbarList3)new CTaskbarList();
            tl3.HrInit();
            tl3.SetOverlayIcon(hwnd, IntPtr.Zero, "");
        } catch {}
    }

    public static void Flash(IntPtr hwnd) {
        var fi = new FLASHWINFO();
        fi.cbSize    = (uint)Marshal.SizeOf(fi);
        fi.hwnd      = hwnd;
        fi.dwFlags   = 15; // FLASHW_ALL | FLASHW_TIMERNOFG
        fi.uCount    = 0;
        fi.dwTimeout = 0;
        FlashWindowEx(ref fi);
    }

    public static void StopFlash(IntPtr hwnd) {
        var fi = new FLASHWINFO();
        fi.cbSize    = (uint)Marshal.SizeOf(fi);
        fi.hwnd      = hwnd;
        fi.dwFlags   = 0; // FLASHW_STOP
        fi.uCount    = 0;
        fi.dwTimeout = 0;
        FlashWindowEx(ref fi);
    }

    // --- Window enumeration ---

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);

    [DllImport("user32.dll")]
    static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hWnd);

    // --- Process tree walking ---

    [DllImport("kernel32.dll")]
    static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll")]
    static extern bool Process32First(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll")]
    static extern bool Process32Next(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr hObject);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    struct PROCESSENTRY32 {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    const uint TH32CS_SNAPPROCESS = 0x00000002;

    static uint GetParentPid(uint pid) {
        IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snapshot == new IntPtr(-1)) return 0;
        try {
            PROCESSENTRY32 pe = new PROCESSENTRY32();
            pe.dwSize = (uint)Marshal.SizeOf(pe);
            if (Process32First(snapshot, ref pe)) {
                do {
                    if (pe.th32ProcessID == pid)
                        return pe.th32ParentProcessID;
                } while (Process32Next(snapshot, ref pe));
            }
        } finally {
            CloseHandle(snapshot);
        }
        return 0;
    }

    public static IntPtr FindAncestorWindow(int startPid) {
        uint currentPid = (uint)startPid;
        var visited = new HashSet<uint>();
        for (int i = 0; i < 15; i++) {
            uint parentPid = GetParentPid(currentPid);
            if (parentPid == 0 || parentPid == currentPid || visited.Contains(parentPid))
                break;
            visited.Add(parentPid);

            IntPtr found = IntPtr.Zero;
            EnumWindows((hWnd, lParam) => {
                uint wndPid;
                GetWindowThreadProcessId(hWnd, out wndPid);
                if (wndPid == parentPid && IsWindowVisible(hWnd)) {
                    int len = GetWindowTextLength(hWnd);
                    if (len > 0) {
                        found = hWnd;
                        return false;
                    }
                }
                return true;
            }, IntPtr.Zero);

            if (found != IntPtr.Zero)
                return found;

            currentPid = parentPid;
        }
        return IntPtr.Zero;
    }

    public static IntPtr FindWindowByToken(string processName, string token) {
        IntPtr found = IntPtr.Zero;
        HashSet<int> pids = null;
        if (!string.IsNullOrEmpty(processName)) {
            pids = new HashSet<int>();
            foreach (var p in Process.GetProcessesByName(processName))
                pids.Add(p.Id);
        }

        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            if (pids != null) {
                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                if (!pids.Contains((int)pid)) return true;
            }
            int len = GetWindowTextLength(hWnd);
            if (len > 0) {
                var sb = new StringBuilder(len + 1);
                GetWindowText(hWnd, sb, sb.Capacity);
                if (sb.ToString().Contains(token)) {
                    found = hWnd;
                    return false;
                }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static string GetProcessNameFromHwnd(IntPtr hwnd) {
        uint pid;
        GetWindowThreadProcessId(hwnd, out pid);
        try {
            var proc = Process.GetProcessById((int)pid);
            return proc.ProcessName;
        } catch { return ""; }
    }

    public static IntPtr[] GetVisibleWindowsByProcessName(string processName) {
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
}
"@ -ReferencedAssemblies "System.Drawing"

# --- Find target HWND ---
$hwnd = [IntPtr]::Zero

# Method 1: Token search
if ($Token) {
    $maxRetry = if ($ProcessName) { 15 } else { 3 }
    for ($retry = 0; $retry -lt $maxRetry; $retry++) {
        $hwnd = [NotifyHelper]::FindWindowByToken($ProcessName, $Token)
        if ($hwnd -ne [IntPtr]::Zero) {
            Write-Log "Token match: hwnd=$($hwnd.ToInt64()) retry=$retry"
            break
        }
        Start-Sleep -Milliseconds 200
    }
}

# Method 2: EnumWindows for known ProcessName
if ($hwnd -eq [IntPtr]::Zero -and $ProcessName) {
    $allVisible = @([NotifyHelper]::GetVisibleWindowsByProcessName($ProcessName))
    Write-Log "Token failed, EnumWindows fallback: $($allVisible.Count) visible windows"
    if ($allVisible.Count -gt 0) {
        $hwnd = $allVisible[0]
        Write-Log "Fallback(enum): hwnd=$($hwnd.ToInt64())"
    }
}

# Method 3: Walk parent process chain to find host window (IDE/terminal)
if ($hwnd -eq [IntPtr]::Zero) {
    $hwnd = [NotifyHelper]::FindAncestorWindow($PID)
    if ($hwnd -ne [IntPtr]::Zero) {
        Write-Log "Fallback(ancestor): hwnd=$($hwnd.ToInt64())"
    }
}

if ($hwnd -eq [IntPtr]::Zero) {
    Write-Log "ABORT: no hwnd found"
    exit
}

$hwndVal = $hwnd.ToInt64()

# If ProcessName was empty, detect it from the HWND owner
if (-not $ProcessName) {
    $ProcessName = [NotifyHelper]::GetProcessNameFromHwnd($hwnd)
    Write-Log "Detected ProcessName from HWND: $ProcessName"
    if (-not $GroupKey -or $GroupKey -eq "Unknown") { $GroupKey = $ProcessName }
}

Write-Log "Target: hwnd=$hwndVal ProcessName=$ProcessName GroupKey=$GroupKey"

# --- Create pending file ---
$pendingFile = "$stateDir\pending-$GroupKey-$hwndVal.json"
$pendingData = @{
    GroupKey    = $GroupKey
    ProcessName = $ProcessName
    HWND       = $hwndVal
    Timestamp  = (Get-Date -Format "o")
} | ConvertTo-Json -Compress
Set-Content $pendingFile $pendingData -Encoding UTF8
Write-Log "Pending file created: $pendingFile"

# --- Set dot overlay on ALL visible windows of this ProcessName ---
$allHwnds = @([NotifyHelper]::GetVisibleWindowsByProcessName($ProcessName))
Write-Log "Overlay targets: $($allHwnds.Count) windows"
foreach ($h in $allHwnds) {
    [NotifyHelper]::SetDotOverlay($h)
}

# --- Flash target HWND only ---
[NotifyHelper]::Flash($hwnd)
Write-Log "Flash applied to hwnd=$hwndVal"

# --- Check if watcher is running, start if not ---
$lockFile = "$stateDir\watcher.lock"
$watcherAlive = $false

if (Test-Path $lockFile) {
    try {
        $oldPid = [int](Get-Content $lockFile -Raw).Trim()
        $watcherAlive = [bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)
    } catch {}
}

if (-not $watcherAlive) {
    $watchScript = "$PSScriptRoot\taskbar-watch.ps1"
    Start-Process powershell.exe `
        -ArgumentList "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$watchScript`"" `
        -WindowStyle Hidden
    Write-Log "Watcher started"
} else {
    Write-Log "Watcher already running (pid=$oldPid)"
}

Write-Log "=== DONE ==="
