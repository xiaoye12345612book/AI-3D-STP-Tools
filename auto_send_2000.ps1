<#
.SYNOPSIS
  Win10 Native Auto-Splitter & Paste-Sender (<=2000 chars per chunk)
.DESCRIPTION
  Uses Win32 user32.dll keybd_event with hardware scan codes (replaces unreliable SendKeys),
  Clipboard retry for Win10 Clipboard History lock safety, live target window detection,
  and selectable Enter / Ctrl+Enter sending.
.USAGE
  powershell -STA -NoProfile -ExecutionPolicy Bypass -File "C:\Users\900713\Desktop\auto_send_2000.ps1"
#>

param(
    [string]$FilePath = "",
    [int]$MaxChars = 2000,
    [bool]$AddPartHeader = $false,
    [double]$PasteWaitSec = 0.6,
    [double]$IntervalSec = 2.0,
    [int]$StartChunk = 1,
    [int]$CountdownSec = 5
)

# 1. Ensure STA mode (required for Clipboard & OpenFileDialog)
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    Write-Host "Restarting in STA mode..." -ForegroundColor Yellow
    $scriptPath = $MyInvocation.MyCommand.Path
    $argList = @(
        "-STA", "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", "`"$scriptPath`"",
        "-MaxChars", $MaxChars,
        "-StartChunk", $StartChunk,
        "-IntervalSec", $IntervalSec
    )
    if ($FilePath -ne "") { $argList += @("-FilePath", "`"$FilePath`"") }
    Start-Process powershell.exe -ArgumentList $argList
    exit
}

Add-Type -AssemblyName System.Windows.Forms

# 2. Load native Win32 input & window APIs (hardware scan codes for Win10 Chrome/Electron/Desktop apps)
$win32Code = @"
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class Win10Input {
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const byte VK_CONTROL = 0x11;
    private const byte VK_SHIFT   = 0x10;
    private const byte VK_MENU    = 0x12;
    private const byte VK_V       = 0x56;
    private const byte VK_RETURN  = 0x0D;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKey(uint uCode, uint uMapType);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    public static string GetTitle(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return "(None)";
        StringBuilder sb = new StringBuilder(256);
        int len = GetWindowText(hWnd, sb, sb.Capacity);
        return len > 0 ? sb.ToString() : "(Untitled)";
    }

    private static byte Scan(byte vk) {
        return (byte)MapVirtualKey((uint)vk, 0);
    }

    public static void ReleaseModifiers() {
        keybd_event(VK_CONTROL, Scan(VK_CONTROL), KEYEVENTF_KEYUP, UIntPtr.Zero);
        keybd_event(VK_SHIFT,   Scan(VK_SHIFT),   KEYEVENTF_KEYUP, UIntPtr.Zero);
        keybd_event(VK_MENU,    Scan(VK_MENU),    KEYEVENTF_KEYUP, UIntPtr.Zero);
        Thread.Sleep(25);
    }

    public static void SendCtrlV() {
        ReleaseModifiers();
        byte scCtrl = Scan(VK_CONTROL);
        byte scV    = Scan(VK_V);
        keybd_event(VK_CONTROL, scCtrl, 0, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_V, scV, 0, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_V, scV, KEYEVENTF_KEYUP, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_CONTROL, scCtrl, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }

    public static void SendEnter() {
        ReleaseModifiers();
        byte scRet = Scan(VK_RETURN);
        keybd_event(VK_RETURN, scRet, 0, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_RETURN, scRet, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }

    public static void SendCtrlEnter() {
        ReleaseModifiers();
        byte scCtrl = Scan(VK_CONTROL);
        byte scRet  = Scan(VK_RETURN);
        keybd_event(VK_CONTROL, scCtrl, 0, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_RETURN, scRet, 0, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_RETURN, scRet, KEYEVENTF_KEYUP, UIntPtr.Zero);
        Thread.Sleep(45);
        keybd_event(VK_CONTROL, scCtrl, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }
}
"@

if (-not ("Win10Input" -as [type])) {
    Add-Type -TypeDefinition $win32Code -Language CSharp
}

function Set-ClipboardSafe([string]$text) {
    for ($try = 1; $try -le 10; $try++) {
        try {
            [System.Windows.Forms.Clipboard]::SetText($text)
            return $true
        } catch {
            Start-Sleep -Milliseconds 80
        }
    }
    return $false
}

# 3. Pick file via native OpenFileDialog if not provided
if ([string]::IsNullOrEmpty($FilePath)) {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = "Select JSON or TXT file to split and auto-send (<=2000 chars)"
    $dlg.Filter = "JSON/Text Files (*.json;*.txt)|*.json;*.txt|All Files (*.*)|*.*"
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        Write-Host "Cancelled." -ForegroundColor Yellow
        exit
    }
    $FilePath = $dlg.FileName
}

if (-not (Test-Path -LiteralPath $FilePath)) {
    Write-Host "File not found: $FilePath" -ForegroundColor Red
    Read-Host "Press Enter to exit"
    exit 1
}

# 4. Read UTF-8 text and split strictly <= MaxChars
$content = [System.IO.File]::ReadAllText($FilePath, [System.Text.Encoding]::UTF8)
if ($content.Length -eq 0) {
    Write-Host "File is empty!" -ForegroundColor Red
    Read-Host "Press Enter to exit"
    exit 1
}

$chunks = New-Object System.Collections.ArrayList
if (-not $AddPartHeader) {
    for ($i = 0; $i -lt $content.Length; $i += $MaxChars) {
        $len = [Math]::Min($MaxChars, $content.Length - $i)
        [void]$chunks.Add($content.Substring($i, $len))
    }
} else {
    $estTotal = [Math]::Max(1, [int][Math]::Ceiling($content.Length / ($MaxChars - 24)))
    for ($p = 0; $p -lt 3; $p++) {
        $hdrLen = ("[PART $estTotal/$estTotal]`n").Length
        $bodyCap = [Math]::Max(50, $MaxChars - $hdrLen)
        $estTotal = [Math]::Max(1, [int][Math]::Ceiling($content.Length / $bodyCap))
    }
    $hdrLen = ("[PART $estTotal/$estTotal]`n").Length
    $bodyCap = [Math]::Max(50, $MaxChars - $hdrLen)
    $idx = 1
    for ($i = 0; $i -lt $content.Length; $i += $bodyCap) {
        $len = [Math]::Min($bodyCap, $content.Length - $i)
        [void]$chunks.Add("[PART $idx/$estTotal]`n" + $content.Substring($i, $len))
        $idx++
    }
}

$total = $chunks.Count
if ($StartChunk -lt 1 -or $StartChunk -gt $total) { $StartChunk = 1 }

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "File:        $FilePath"
Write-Host "Total Chars: $($content.Length) | Max/Chunk: $MaxChars | Chunks: $total" -ForegroundColor Green
Write-Host "Start Chunk: $StartChunk | Interval: $IntervalSec s | PasteWait: $PasteWaitSec s"
Write-Host "==================================================" -ForegroundColor Cyan

# Select Send Key interactively
$modeInput = Read-Host "Send mode: [1] Enter (default)  [2] Ctrl+Enter  (press Enter for 1)"
$useCtrlEnter = ($modeInput -eq "2")
$modeLabel = if ($useCtrlEnter) { "Ctrl+Enter" } else { "Enter" }
Write-Host "Selected send key: $modeLabel" -ForegroundColor Green

$consoleHwnd = [Win10Input]::GetConsoleWindow()

Read-Host "Press [Enter], then IMMEDIATELY click inside G-Platform input box"

# 5. Countdown with live active window detection
$targetHwnd = [IntPtr]::Zero
while ($true) {
    for ($s = $CountdownSec; $s -ge 1; $s--) {
        $curHwnd = [Win10Input]::GetForegroundWindow()
        $curTitle = [Win10Input]::GetTitle($curHwnd)
        Write-Host ("[{0}s] Active window: {1}" -f $s, $curTitle) -ForegroundColor Yellow
        Start-Sleep -Seconds 1
    }
    $targetHwnd = [Win10Input]::GetForegroundWindow()
    if ($targetHwnd -ne [IntPtr]::Zero -and $targetHwnd -ne $consoleHwnd) {
        break
    }
    Write-Host "WARNING: Focus is still on PowerShell! Click inside G-Platform input box now..." -ForegroundColor Red
}

$targetTitle = [Win10Input]::GetTitle($targetHwnd)
Write-Host "Locked target window: $targetTitle" -ForegroundColor Cyan
Write-Host "Tip: Click back to this PowerShell window anytime to PAUSE/STOP." -ForegroundColor Yellow

# 6. Loop: Clipboard -> Win32 Ctrl+V -> Win32 Enter/Ctrl+Enter
$pasteMs = [int]($PasteWaitSec * 1000)
$intervalMs = [int]($IntervalSec * 1000)

for ($n = $StartChunk; $n -le $total; $n++) {
    # Safety check: if user switched back to PowerShell, pause cleanly
    $fg = [Win10Input]::GetForegroundWindow()
    if ($fg -eq $consoleHwnd) {
        Write-Host "Paused at chunk $n/$total (PowerShell focused)." -ForegroundColor Yellow
        $ans = Read-Host "Press [Enter] to resume (3s countdown), or type Q to quit"
        if ($ans -match "^[Qq]") {
            Write-Host "Stopped at chunk $n/$total. Next time use -StartChunk $n" -ForegroundColor Yellow
            exit 0
        }
        for ($r = 3; $r -ge 1; $r--) {
            Write-Host "Resuming in $r s... Click G-Platform input box!" -ForegroundColor Yellow
            Start-Sleep -Seconds 1
        }
        $targetHwnd = [Win10Input]::GetForegroundWindow()
    } else {
        [void][Win10Input]::SetForegroundWindow($targetHwnd)
    }

    $text = $chunks[$n - 1]
    $ok = Set-ClipboardSafe $text
    if (-not $ok) {
        Write-Host "[$n/$total] Clipboard busy, failed to copy!" -ForegroundColor Red
        break
    }
    Start-Sleep -Milliseconds 150

    # Hardware-level Ctrl+V paste
    [Win10Input]::SendCtrlV()
    Start-Sleep -Milliseconds $pasteMs

    # Hardware-level Enter or Ctrl+Enter
    if ($useCtrlEnter) {
        [Win10Input]::SendCtrlEnter()
    } else {
        [Win10Input]::SendEnter()
    }

    Write-Host ("[{0}/{1}] Pasted & Sent via {2} ({3} chars)" -f $n, $total, $modeLabel, $text.Length) -ForegroundColor Green

    if ($n -lt $total) {
        Start-Sleep -Milliseconds $intervalMs
    }
}

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "All $total chunks sent!" -ForegroundColor Green
Read-Host "Press Enter to close"
