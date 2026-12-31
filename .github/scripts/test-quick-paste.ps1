# Run only on a clean GitHub-hosted Windows runner. Never use a desktop user's Ditto instance.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    (Get-Process -Name Ditto -ErrorAction SilentlyContinue)) { throw 'Expected an isolated GitHub runner' }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class QuickPasteProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string name, IntPtr title);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr data);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hwnd, EnumWindowsProc callback, IntPtr data);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hwnd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hwnd, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd, ref Point point);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd, int id);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendText(IntPtr hwnd, int msg, IntPtr wp, string text);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool paint);
    [DllImport("user32.dll")] public static extern int GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetWindowRgn(IntPtr hwnd, IntPtr region);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int dx, int dy);
    [DllImport("gdi32.dll")] public static extern bool EqualRgn(IntPtr a, IntPtr b);
    [DllImport("gdi32.dll")] public static extern bool PtInRegion(IntPtr region, int x, int y);
    [DllImport("gdi32.dll")] public static extern int OffsetRgn(IntPtr region, int x, int y);
    [DllImport("gdi32.dll")] public static extern int CombineRgn(IntPtr dest, IntPtr a, IntPtr b, int mode);
    [DllImport("gdi32.dll")] public static extern int SelectClipRgn(IntPtr dc, IntPtr region);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
    public static IntPtr[] ProcessWindows(uint processId) {
        var windows = new System.Collections.Generic.List<IntPtr>();
        EnumWindows((hwnd, data) => { uint owner; GetWindowThreadProcessId(hwnd, out owner); if (owner == processId && IsWindowVisible(hwnd)) windows.Add(hwnd); return true; }, IntPtr.Zero);
        return windows.ToArray();
    }
    public static IntPtr FindVisibleControl(IntPtr window, int id) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(window, (hwnd, data) => { if (GetDlgCtrlID(hwnd) == id && IsWindowVisible(hwnd)) { result = hwnd; return false; } return true; }, IntPtr.Zero);
        return result;
    }
    public static int[] CheckBorder(byte[] pixels, int stride, int width, int height, int radius, IntPtr outer, IntPtr inner) {
        int reference = (height / 2) * stride, count = 0, mismatches = 0;
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                if (x >= radius && x < width - radius && y >= radius && y < height - radius) continue;
                if (!PtInRegion(outer, x, y) || PtInRegion(inner, x, y)) continue;
                ++count;
                int offset = y * stride + 3 * x;
                if (pixels[offset] != pixels[reference] || pixels[offset + 1] != pixels[reference + 1] || pixels[offset + 2] != pixels[reference + 2]) ++mismatches;
            }
        }
        return new int[] { count, mismatches };
    }
}
'@

# Inspect physical pixels even if the runner's display scaling changes in the future.
[void][QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$script:probeResults = [Collections.Generic.List[object]]::new()

function Get-ProbeText([IntPtr]$Window) {
    $text = [Text.StringBuilder]::new(2048)
    [void][QuickPasteProbe]::GetWindowText($Window, $text, $text.Capacity)
    return $text.ToString()
}

function Get-ProbeRect([IntPtr]$Window) {
    $rect = [QuickPasteProbe+Rect]::new()
    if (-not [QuickPasteProbe]::GetWindowRect($Window, [ref]$rect)) { throw 'Cannot read window rectangle' }
    return $rect
}

function Save-ProbeImage([IntPtr]$Window, [string]$Name, [IntPtr]$Region = [IntPtr]::Zero) {
    $rect = Get-ProbeRect $Window
    $image = [Drawing.Bitmap]::new($rect.Right - $rect.Left, $rect.Bottom - $rect.Top, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($image)
    $graphics.Clear([Drawing.Color]::SlateGray)
    $dc = $graphics.GetHdc()
    try {
        if ($Region -ne [IntPtr]::Zero) { [void][QuickPasteProbe]::SelectClipRgn($dc, $Region) }
        if (-not [QuickPasteProbe]::PrintWindow($Window, $dc, 2)) { throw 'Window capture failed' }
    } finally { $graphics.ReleaseHdc($dc); $graphics.Dispose() }
    if ($Name) { $image.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png) }
    return $image
}

function Test-PopupInterior([IntPtr]$Window, [int]$Width, [int]$Height, [int]$Radius, [int]$Dpi, [string]$Name) {
    $windowRect = Get-ProbeRect $Window
    $client = [QuickPasteProbe+Rect]::new()
    $origin = [QuickPasteProbe+Point]::new()
    [void][QuickPasteProbe]::GetClientRect($Window, [ref]$client)
    [void][QuickPasteProbe]::ClientToScreen($Window, [ref]$origin)
    $border = [int][math]::Floor(2 * $Dpi / 96 + 0.5)
    $margins = @(($origin.X - $windowRect.Left), ($origin.Y - $windowRect.Top),
        ($windowRect.Right - $origin.X - $client.Right), ($windowRect.Bottom - $origin.Y - $client.Bottom))
    if (@($margins | Where-Object { $_ -eq $border }).Count -lt 3 -or
        @($margins | Where-Object { $_ -lt $border }).Count -gt 0) {
        throw "Incorrect client margins for $Name at $Dpi DPI: $($margins -join ',')"
    }
    $innerRadius = [math]::Max(0, $Radius - $border)
    $interior = [QuickPasteProbe]::CreateRoundRectRgn($border, $border, $Width - $border + 1, $Height - $border + 1, 2 * $innerRadius, 2 * $innerRadius)
    $childRegion = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
    $outside = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
    $children = 0
    try {
        if ($Radius -gt 0) {
            for ($child = [QuickPasteProbe]::GetWindow($Window, 5); $child -ne [IntPtr]::Zero; $child = [QuickPasteProbe]::GetWindow($child, 2)) {
                if (-not [QuickPasteProbe]::IsWindowVisible($child)) { continue }
                $bounds = Get-ProbeRect $child
                if ([QuickPasteProbe]::GetWindowRgn($child, $childRegion) -eq 0) {
                    throw "Unclipped child $([QuickPasteProbe]::GetDlgCtrlID($child)) for $Name"
                }
                [void][QuickPasteProbe]::OffsetRgn($childRegion, $bounds.Left - $windowRect.Left, $bounds.Top - $windowRect.Top)
                if ([QuickPasteProbe]::CombineRgn($outside, $childRegion, $interior, 4) -ne 1) { # RGN_DIFF, NULLREGION
                    throw "Child $([QuickPasteProbe]::GetDlgCtrlID($child)) overlaps the rounded border for $Name"
                }
                ++$children
            }
            if ($children -lt 2) { throw "Too few visible children for $Name" }
        }
        $script:probeResults.Add([ordered]@{name=$Name; width=$Width; height=$Height; actualDpi=$Dpi;
            borderPixels=$border; clientMargins=$margins; clippedVisibleChildren=$children})
    } finally {
        [void][QuickPasteProbe]::DeleteObject($interior)
        [void][QuickPasteProbe]::DeleteObject($childRegion)
        [void][QuickPasteProbe]::DeleteObject($outside)
    }
}

function Test-PopupSize([IntPtr]$Window, [int]$Width, [int]$Height, [int]$Radius, [string]$Name, [bool]$Resize = $true) {
    if ($Resize -and -not [QuickPasteProbe]::MoveWindow($Window, 10, 10, $Width, $Height, $true)) { throw 'Resize failed' }
    Start-Sleep -Milliseconds 300
    $dpi = [QuickPasteProbe]::GetDpiForWindow($Window)
    $r = [int][math]::Floor($Radius * $dpi / 96 + 0.5)
    $actual = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
    $expected = [QuickPasteProbe]::CreateRoundRectRgn(0, 0, $Width + 1, $Height + 1, 2 * $r, 2 * $r)
    try {
        $type = [QuickPasteProbe]::GetWindowRgn($Window, $actual)
        if ($r -eq 0) {
            if ($type -ne 0) { throw 'Square corners should have no clipping region' }
        } elseif ($type -ne 3 -or -not [QuickPasteProbe]::EqualRgn($actual, $expected)) {
            throw "Unexpected clipping region for $Name at $Width x $Height, $dpi DPI"
        }
        Test-PopupInterior $Window $Width $Height $r $dpi $Name
        Write-Host "Verified window at $Width x $Height, $dpi DPI, radius $r px"
        if ($Name) {
            # Capture only the test window, never the runner's desktop.
            $image = Save-ProbeImage $Window $Name $(if ($type -eq 3) { $actual } else { [IntPtr]::Zero })
            $border = [int][math]::Floor(2 * $dpi / 96 + 0.5)
            $innerRadius = [math]::Max(0, $r - $border)
            $inner = [QuickPasteProbe]::CreateRoundRectRgn($border, $border, $Width - $border + 1, $Height - $border + 1, 2 * $innerRadius, 2 * $innerRadius)
            try {
                if ($r -gt 0) {
                    $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, $Width, $Height), [Drawing.Imaging.ImageLockMode]::ReadOnly, $image.PixelFormat)
                    try {
                        $pixels = [byte[]]::new($locked.Stride * $Height)
                        [Runtime.InteropServices.Marshal]::Copy($locked.Scan0, $pixels, 0, $pixels.Length)
                        $counts = [QuickPasteProbe]::CheckBorder($pixels, $locked.Stride, $Width, $Height, $r, $actual, $inner)
                    } finally { $image.UnlockBits($locked) }
                    $checked, $mismatches = $counts
                    if ($checked -eq 0 -or $mismatches -gt 0) { throw "Discontinuous rounded border for ${Name}: $mismatches of $checked pixels differ" }
                    Write-Host "Verified $checked continuous border pixels for $Name"
                    $script:probeResults[$script:probeResults.Count - 1].borderPixelsChecked = $checked
                }
            } finally {
                [void][QuickPasteProbe]::DeleteObject($inner)
                $image.Dispose()
            }
        }
    } finally {
        [void][QuickPasteProbe]::DeleteObject($actual)
        [void][QuickPasteProbe]::DeleteObject($expected)
    }
}

function Test-AdvancedLocalization([IntPtr]$Popup, [int]$ProcessId) {
    # The inherited menu translations contain bare ampersands accepted by TinyXML.
    # Parse only the well-formed string table needed by this check.
    $languageText = Get-Content -Raw -LiteralPath 'dist/Ditto/Language/Chinese Simplified.xml'
    [xml]$language = [regex]::Match($languageText, '(?s)<Ditto_String_Table>.*?</Ditto_String_Table>').Value
    $translated = @{}
    foreach ($id in 'AdvancedOptionsTitle', 'AdvancedCancel', 'AdvancedNextMatch', 'AdvancedOK') {
        $translated[$id] = $language.SelectSingleNode("//Item[@ID='$id']").InnerText
    }
    # Post commands because opening a modal MFC dialog must not block this probe.
    [void][QuickPasteProbe]::PostMessage($Popup, 0x111, 32805, 0) # ID_MENU_OPTIONS
    $limit = [DateTime]::UtcNow.AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 100
        $options = [IntPtr]::Zero
        $advancedButton = [IntPtr]::Zero
        foreach ($window in [QuickPasteProbe]::ProcessWindows($ProcessId)) {
            $button = [QuickPasteProbe]::FindVisibleControl($window, 2124) # IDC_BUTTON_ADVANCED
            if ($button -ne [IntPtr]::Zero) { $options = $window; $advancedButton = $button; break }
        }
        if ([DateTime]::UtcNow -gt $limit) { throw 'Options dialog did not open' }
    } until ($advancedButton -ne [IntPtr]::Zero)
    [void][QuickPasteProbe]::PostMessage($advancedButton, 0xF5, 0, 0) # BM_CLICK
    $limit = [DateTime]::UtcNow.AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 100
        $dialogs = @([QuickPasteProbe]::ProcessWindows($ProcessId) | Where-Object { (Get-ProbeText $_) -eq $translated.AdvancedOptionsTitle })
        if ([DateTime]::UtcNow -gt $limit) { throw 'Translated advanced dialog did not open' }
    } until ($dialogs.Count -eq 1)
    $dialog = $dialogs[0]
    try {
        foreach ($control in @(@(1, 'AdvancedOK'), @(2, 'AdvancedCancel'), @(2124, 'AdvancedNextMatch'))) {
            $text = Get-ProbeText ([QuickPasteProbe]::GetDlgItem($dialog, $control[0]))
            if ($text -ne $translated[$control[1]]) { throw "Untranslated advanced control $($control[0]): $text" }
        }
        (Save-ProbeImage $dialog 'advanced-chinese').Dispose()
        # Exercise both localized and retained English search terms without saving any setting.
        $filter = [QuickPasteProbe]::GetDlgItem($dialog, 5001)
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, 'Web search') # WM_SETTEXT -> EN_CHANGE
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-english-search').Dispose()
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, '圆角')
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-chinese-search').Dispose()
        $script:probeResults.Add([ordered]@{name='advanced-chinese'; actualDpi=[QuickPasteProbe]::GetDpiForWindow($dialog);
            title=(Get-ProbeText $dialog); translatedControls=3; searchTerms=@('Web search', '圆角');
            propertyRowsAndSearchSelection='Captured for visual inspection; not asserted through inaccessible MFC row internals'})
    } finally {
        [void][QuickPasteProbe]::PostMessage($dialog, 0x111, 2, 0) # Cancel without saving
        Start-Sleep -Milliseconds 150
        [void][QuickPasteProbe]::PostMessage($options, 0x10, 0, 0) # WM_CLOSE
    }
}

function Test-QuickPaste([string]$Name, [int]$Radius, [string[]]$Options) {
    $dir = Join-Path $env:RUNNER_TEMP ("ditto-" + [guid]::NewGuid())
    Copy-Item -LiteralPath 'dist/Ditto' -Destination $dir -Recurse
    $settings = Join-Path $dir 'Ditto.Settings'
    $db = Join-Path $dir 'Ditto.db'
    $exe = Join-Path $dir 'Ditto.exe'
    if (!(Test-Path -LiteralPath "$dir/portable") -or (Test-Path -LiteralPath $db)) { throw 'Expected a clean portable copy' }
    @('[Ditto]', 'ConnectedToClipboard=0', 'EnsureConnected2=0', 'DittoHotKey=0', 'AllowFriends=0',
      'DisableRecieve=1', 'CheckForUpdates=0', 'ShowStartupMessage=0', 'DoNotHideOnDeactivate=1',
      'LanguageFile=Chinese Simplified', 'DrawThumbnail=0') + $Options | Set-Content -LiteralPath $settings -Encoding Unicode
    Write-Host "Starting isolated test for $Name"
    $app = Start-Process $exe -ArgumentList '/Disconnect' -WorkingDirectory $dir -WindowStyle Hidden -PassThru
    try {
        $limit = [DateTime]::UtcNow.AddSeconds(20)
        while ((Get-Content -Raw -LiteralPath $settings) -notmatch '(?m)^MainhWnd=[1-9]') {
            if ($app.HasExited -or [DateTime]::UtcNow -gt $limit) { throw "Ditto failed to start for $Name, exit code $($app.ExitCode), database exists $(Test-Path -LiteralPath $db)" }
            Start-Sleep -Milliseconds 150
        }
        if (!(Test-Path -LiteralPath $db)) { throw 'No portable database' }
        @'
import sqlite3, sys, time
with sqlite3.connect(sys.argv[1]) as db:
    assert db.execute('SELECT COUNT(*) FROM Main').fetchone()[0] == 0
    for i, text in enumerate(['Project notes', 'Meeting agenda', 'Draft for review', 'Design references',
                              'Source files', 'Build instructions', 'Window settings', 'Sample text',
                              'Release checklist', 'Keyboard shortcuts', 'More clips']):
        db.execute('''INSERT INTO Main (mText,lDate,bIsGroup,lParentID,clipOrder,stickyClipOrder,lastPasteDate)
                      VALUES (?,?,0,-1,?,-2147483647,?)''', (text, int(time.time()), 11-i, int(time.time()) if i==2 else 0))
'@ | python - $db
        if ($LASTEXITCODE -ne 0) { throw 'Failed to create test rows' }
        Start-Process $exe -ArgumentList '/Open' -WorkingDirectory $dir -WindowStyle Hidden -Wait
        $limit = [DateTime]::UtcNow.AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 150
            $wnd = [QuickPasteProbe]::FindWindow('QPasteClass', [IntPtr]::Zero)
            [uint32]$owner = 0
            [void][QuickPasteProbe]::GetWindowThreadProcessId($wnd, [ref]$owner)
            $list = [QuickPasteProbe]::GetDlgItem($wnd, 0x201)
            $count = [QuickPasteProbe]::SendMessage($list, 0x1004, 0, 0).ToInt32() # LVM_GETITEMCOUNT
            if ($app.HasExited -or [DateTime]::UtcNow -gt $limit) { throw "Popup not ready for $Name, handle $wnd, count $count" }
        } until ($owner -eq $app.Id -and [QuickPasteProbe]::IsWindowVisible($wnd) -and $count -eq 11)
        $initial = Get-ProbeRect $wnd
        Test-PopupSize $wnd ($initial.Right - $initial.Left) ($initial.Bottom - $initial.Top) $Radius "$Name-initial" $false
        Test-PopupSize $wnd 340 270 $Radius "$Name-small"
        Test-PopupSize $wnd 420 540 $Radius $Name
        # LVM_GETCOUNTPERPAGE reports how many complete rows fit in the list.
        $rows = [QuickPasteProbe]::SendMessage($list, 0x1028, 0, 0).ToInt32()
        if ($rows -le 0) { throw "No complete rows visible for $Name" }
        Write-Host "$Name fits $rows full rows"
        if ($Name -eq 'default') { Test-AdvancedLocalization $wnd $app.Id }
        return $rows
    } finally {
        if (!$app.HasExited) {
            Start-Process $exe -ArgumentList '/Exit' -WorkingDirectory $dir -WindowStyle Hidden -Wait
            if (!$app.WaitForExit(5000)) { $app.Kill() }
        }
    }
}

New-Item -ItemType Directory -Path checks -Force | Out-Null
try {
    $defaultRows = Test-QuickPaste 'default' 12 @()
    $squareRows = Test-QuickPaste 'square' 0 @('QuickPasteCornerRadius=0', 'FirstTenHotKeysFontSize=14', 'ShowIfClipWasPasted=0')
    $singleLine = @('QuickPasteCornerRadius=24', 'FirstTenHotKeysFontSize=24', 'LinesPerRow=1')
    $largeRows = Test-QuickPaste 'large' 24 $singleLine
    $hiddenRows = Test-QuickPaste 'hidden' 24 ($singleLine + 'ShowTextForFirstTenHotKeys=0')
    if ($defaultRows -ne $squareRows -or $largeRows -ge $hiddenRows) {
        throw 'Unexpected row height when changing or hiding the shortcut digits'
    }
    # Default caption is right. Cover the remaining edges and native scrollbar mode.
    [void](Test-QuickPaste 'caption-bottom' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=2'))
    [void](Test-QuickPaste 'caption-left' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=3'))
    [void](Test-QuickPaste 'caption-top-native-scrollbar' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=4', 'UseModernScrollBar=0', 'ShowScrollBar=1'))
} finally {
    [ordered]@{environment='Isolated GitHub-hosted Windows'; dpiCoverage='Actual runner DPI only; no fabricated WM_DPICHANGED. Real high-DPI startup and monitor migration require physical-machine testing.';
        checks=$script:probeResults} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath 'checks/window-checks.json' -Encoding utf8
}
