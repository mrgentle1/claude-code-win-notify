param(
    [string]$Title = "Notification",
    [string]$Message = "",
    [string]$Logo = "",
    [string]$ProcessName = "",
    [string]$Token = ""
)

$basePath = $PSScriptRoot
$activateExe = "$basePath\activate-terminal.exe"

# Use default logo if not specified or file doesn't exist
if (-not $Logo -or -not (Test-Path $Logo)) {
    $Logo = "$basePath\claude-logo.png"
}

# Auto-register claude-focus: protocol handler
# activate-terminal.exe directly handles claude-focus:<hwnd> URLs
# ACK is handled by taskbar-watch.ps1's WinEventHook on foreground change
$regPath = 'HKCU:\SOFTWARE\Classes\claude-focus'
$expectedCmd = "`"$activateExe`" `"%1`""
$needsUpdate = $false
if (-not (Test-Path "$regPath\shell\open\command")) {
    $needsUpdate = $true
} else {
    $current = (Get-ItemProperty "$regPath\shell\open\command" -ErrorAction SilentlyContinue).'(default)'
    if ($current -ne $expectedCmd) { $needsUpdate = $true }
}
if ($needsUpdate) {
    New-Item -Path $regPath -Force | Out-Null
    Set-ItemProperty -Path $regPath -Name '(Default)' -Value 'URL:Claude Focus Protocol'
    Set-ItemProperty -Path $regPath -Name 'URL Protocol' -Value ''
    New-Item -Path "$regPath\DefaultIcon" -Force | Out-Null
    Set-ItemProperty -Path "$regPath\DefaultIcon" -Name '(Default)' -Value "$activateExe,0"
    New-Item -Path "$regPath\shell\open\command" -Force | Out-Null
    Set-ItemProperty -Path "$regPath\shell\open\command" -Name '(Default)' -Value $expectedCmd
}

# --- Find terminal/IDE window handle via EnumWindows + Token ---
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public class WindowFinder {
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

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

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
        public uint dwSize; public uint cntUsage; public uint th32ProcessID;
        public IntPtr th32DefaultHeapID; public uint th32ModuleID; public uint cntThreads;
        public uint th32ParentProcessID; public int pcPriClassBase; public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }

    static uint GetParentPid(uint pid) {
        IntPtr snapshot = CreateToolhelp32Snapshot(0x00000002, 0);
        if (snapshot == new IntPtr(-1)) return 0;
        try {
            PROCESSENTRY32 pe = new PROCESSENTRY32();
            pe.dwSize = (uint)Marshal.SizeOf(pe);
            if (Process32First(snapshot, ref pe)) {
                do { if (pe.th32ProcessID == pid) return pe.th32ParentProcessID; }
                while (Process32Next(snapshot, ref pe));
            }
        } finally { CloseHandle(snapshot); }
        return 0;
    }

    public static IntPtr FindAncestorWindow(int startPid) {
        uint currentPid = (uint)startPid;
        var visited = new HashSet<uint>();
        for (int i = 0; i < 15; i++) {
            uint parentPid = GetParentPid(currentPid);
            if (parentPid == 0 || parentPid == currentPid || visited.Contains(parentPid)) break;
            visited.Add(parentPid);
            IntPtr found = IntPtr.Zero;
            EnumWindows((hWnd, lParam) => {
                uint wndPid; GetWindowThreadProcessId(hWnd, out wndPid);
                if (wndPid == parentPid && IsWindowVisible(hWnd)) {
                    if (GetWindowTextLength(hWnd) > 0) { found = hWnd; return false; }
                }
                return true;
            }, IntPtr.Zero);
            if (found != IntPtr.Zero) return found;
            currentPid = parentPid;
        }
        return IntPtr.Zero;
    }

    public static string GetWindowTitle(IntPtr hWnd) {
        int len = GetWindowTextLength(hWnd);
        if (len == 0) return "";
        var sb = new StringBuilder(len + 1);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static IntPtr FindWindowByToken(string processName, string token) {
        IntPtr found = IntPtr.Zero;
        var pids = new HashSet<int>();
        foreach (var p in Process.GetProcessesByName(processName))
            pids.Add(p.Id);

        EnumWindows((hWnd, lParam) => {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (pids.Contains((int)pid) && IsWindowVisible(hWnd)) {
                int len = GetWindowTextLength(hWnd);
                if (len > 0) {
                    var sb = new StringBuilder(len + 1);
                    GetWindowText(hWnd, sb, sb.Capacity);
                    if (sb.ToString().Contains(token)) {
                        found = hWnd;
                        return false;
                    }
                }
            }
            return true;
        }, IntPtr.Zero);
        return found;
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
"@

$hwnd = [IntPtr]::Zero

# Method 1: Token-based
if ($ProcessName -and $Token) {
    for ($retry = 0; $retry -lt 15; $retry++) {
        $hwnd = [WindowFinder]::FindWindowByToken($ProcessName, $Token)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 200
    }
}

# Method 2: Fallback — ProcessName + EnumWindows
if ($hwnd -eq [IntPtr]::Zero -and $ProcessName) {
    $fgHwnd = [WindowFinder]::GetForegroundWindow()
    $candidates = @([WindowFinder]::GetVisibleWindowsByProcessName($ProcessName))
    $defaultTitles = @('Windows PowerShell', 'Command Prompt', 'PowerShell', 'cmd', 'Administrator: Windows PowerShell')
    $preferred = @()
    $generic = @()
    foreach ($c in $candidates) {
        if ($c -eq $fgHwnd) { continue }
        $title = [WindowFinder]::GetWindowTitle($c)
        if ($defaultTitles -contains $title -or $title -match '^Administrator:') {
            $generic += $c
        } else { $preferred += $c }
    }
    if ($preferred.Count -gt 0) { $hwnd = $preferred[0] }
    elseif ($generic.Count -gt 0) { $hwnd = $generic[0] }
    elseif ($candidates.Count -gt 0) { $hwnd = $candidates[0] }
}

# Method 3: Walk parent process chain
if ($hwnd -eq [IntPtr]::Zero) {
    $hwnd = [WindowFinder]::FindAncestorWindow($PID)
}

if ($hwnd -eq [IntPtr]::Zero) { exit }

# Encode HWND directly in protocol URL (each toast carries its own target)
$hwndVal = $hwnd.ToInt64()

# Show toast with protocol activation on click
Import-Module BurntToast

$text1 = New-BTText -Content "Claude Code: $Title"
$text2 = New-BTText -Content $Message

$toastParams = @{
    Children = $text1, $text2
}

if (Test-Path $Logo) {
    $appLogo = New-BTImage -Source $Logo -AppLogoOverride
    $toastParams.AppLogoOverride = $appLogo
}

$binding = New-BTBinding @toastParams
$visual = New-BTVisual -BindingGeneric $binding
$content = New-BTContent -Visual $visual -Launch "claude-focus:$hwndVal" -ActivationType Protocol

Submit-BTNotification -Content $content
