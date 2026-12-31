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
    [StructLayout(LayoutKind.Sequential, CharSet=System.Runtime.InteropServices.CharSet.Unicode)] public struct LogFont {
        public int Height, Width, Escapement, Orientation, Weight;
        public byte Italic, Underline, StrikeOut, CharSet, OutPrecision, ClipPrecision, Quality, PitchAndFamily;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string FaceName;
    }
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string name, IntPtr title);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr data);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hwnd, EnumWindowsProc callback, IntPtr data);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hwnd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")] public static extern int GetWindowStyle(IntPtr hwnd, int index);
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
    [DllImport("gdi32.dll", CharSet=CharSet.Unicode, EntryPoint="GetObjectW")] public static extern int GetFontObject(IntPtr font, int bytes, out LogFont value);
    [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr VirtualAllocEx(IntPtr process, IntPtr address, UIntPtr bytes, uint allocation, uint protection);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool WriteProcessMemory(IntPtr process, IntPtr address, byte[] bytes, UIntPtr length, out UIntPtr written);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadProcessMemory(IntPtr process, IntPtr address, byte[] bytes, UIntPtr length, out UIntPtr read);
    [DllImport("kernel32.dll")] static extern bool VirtualFreeEx(IntPtr process, IntPtr address, UIntPtr size, uint type);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    public static LogFont ReadFont(IntPtr window) {
        LogFont font;
        if (GetFontObject(SendMessage(window, 0x31, IntPtr.Zero, IntPtr.Zero), Marshal.SizeOf(typeof(LogFont)), out font) == 0)
            throw new InvalidOperationException("Cannot read the test control's font");
        return font;
    }
    public static string WindowClass(IntPtr window) {
        var text = new System.Text.StringBuilder(128);
        GetClassName(window, text, text.Capacity);
        return text.ToString();
    }
    public static Rect TreeTextRect(IntPtr tree, IntPtr item, uint expectedProcessId) {
        // TVM_GETITEMRECT is above WM_USER, so Windows does not marshal its RECT.
        // Allocate only this 16-byte query buffer in the isolated test process.
        uint owner;
        GetWindowThreadProcessId(tree, out owner);
        if (owner != expectedProcessId) throw new InvalidOperationException("Unexpected test tree owner");
        IntPtr process = OpenProcess(0x38, false, owner), buffer = IntPtr.Zero;
        if (process == IntPtr.Zero) throw new InvalidOperationException("Cannot open the test process");
        try {
            buffer = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)16, 0x3000, 4);
            byte[] bytes = new byte[16];
            Array.Copy(BitConverter.GetBytes(item.ToInt64()), bytes, IntPtr.Size);
            UIntPtr transferred;
            if (buffer == IntPtr.Zero || !WriteProcessMemory(process, buffer, bytes, (UIntPtr)16, out transferred) || transferred.ToUInt64() != 16 ||
                SendMessage(tree, 0x1104, (IntPtr)1, buffer) == IntPtr.Zero ||
                !ReadProcessMemory(process, buffer, bytes, (UIntPtr)16, out transferred) || transferred.ToUInt64() != 16)
                throw new InvalidOperationException("Cannot read the test tree's item rectangle");
            return new Rect { Left=BitConverter.ToInt32(bytes, 0), Top=BitConverter.ToInt32(bytes, 4),
                Right=BitConverter.ToInt32(bytes, 8), Bottom=BitConverter.ToInt32(bytes, 12) };
        } finally {
            if (buffer != IntPtr.Zero) VirtualFreeEx(process, buffer, UIntPtr.Zero, 0x8000);
            CloseHandle(process);
        }
    }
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

# Check only pixels safely inside the PNG's transparent area. Expanding the
# alpha mask by one pixel covers GDI+ edge interpolation and the pressed offset.
# Comparing with nearby parent background also supports colored/dark themes.
function Get-ProbeButtonPixels([Drawing.Bitmap]$Image, [Drawing.Bitmap]$Icon, [Drawing.Rectangle]$Bounds,
    [Drawing.Color]$Background, [IntPtr]$Region = [IntPtr]::Zero) {
    $checked, $mismatches = 0, 0
    for ($y = 1; $y -lt $Bounds.Height - 1; ++$y) {
        for ($x = 1; $x -lt $Bounds.Width - 1; ++$x) {
            if ($Region -ne [IntPtr]::Zero -and -not [QuickPasteProbe]::PtInRegion($Region, $x, $y)) { continue }
            $transparent = $true
            for ($dy = -1; $dy -le 1 -and $transparent; ++$dy) {
                for ($dx = -1; $dx -le 1; ++$dx) {
                    $ix = $x + $dx
                    $iy = $y + $dy
                    if ($ix -ge 0 -and $iy -ge 0 -and $ix -lt $Icon.Width -and $iy -lt $Icon.Height -and $Icon.GetPixel($ix, $iy).A -ne 0) {
                        $transparent = $false
                        break
                    }
                }
            }
            if (-not $transparent) { continue }
            ++$checked
            $pixel = $Image.GetPixel($Bounds.X + $x, $Bounds.Y + $y)
            if ([math]::Abs([int]$pixel.R - $Background.R) -gt 4 -or
                [math]::Abs([int]$pixel.G - $Background.G) -gt 4 -or
                [math]::Abs([int]$pixel.B - $Background.B) -gt 4) { ++$mismatches }
        }
    }
    return [ordered]@{transparentPixelsChecked=$checked; backgroundMismatches=$mismatches}
}

function Test-ButtonBackground([IntPtr]$Window, [Drawing.Bitmap]$Image, [string]$Name, [string]$State = 'normal') {
    $windowRect = Get-ProbeRect $Window
    $dpi = [QuickPasteProbe]::GetDpiForWindow($Window)
    $buttons = @()
    foreach ($id in 0x205, 0x210, 0x207) {
        $button = [QuickPasteProbe]::GetDlgItem($Window, $id)
        if ($button -eq [IntPtr]::Zero -or -not [QuickPasteProbe]::IsWindowVisible($button)) { continue }
        $rect = Get-ProbeRect $button
        $bounds = [Drawing.Rectangle]::new($rect.Left - $windowRect.Left, $rect.Top - $windowRect.Top,
            $rect.Right - $rect.Left, $rect.Bottom - $rect.Top)
        if ($bounds.Width -le 2 -or $bounds.Height -le 2) { throw "Undersized icon button $id for $Name" }
        # Follow LoadStdImageDPI's resource thresholds, including its capped
        # return-button resources above 200% (do not scale the PNG mask).
        $thresholds = if ($id -eq 0x207) { @(192,168,144,120,96) } else { @(336,312,288,264,240,216,192,168,144,120,96) }
        $threshold = @($thresholds | Where-Object { $_ -le [math]::Max(96, $dpi) })[0]
        $size = if ($id -eq 0x207) { [int]($threshold / 6) } else { [int]($threshold / 4) }
        $asset = if ($id -eq 0x205) { "open_folder_$size" }
            elseif ($id -eq 0x207) { "return_$size" }
            elseif ($threshold -le 192) { "system_menu_2_$size" } else { "system_menu_$size" }
        $icon = [Drawing.Bitmap]::new((Join-Path $PWD "res/$asset.png"))
        $region = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
        try {
            $regionType = [QuickPasteProbe]::GetWindowRgn($button, $region)
            $gap = [math]::Max(1, [int][math]::Floor(2 * $dpi / 96 + 0.5))
            # Bottom buttons have an empty strip above; the return button has
            # an empty gap before the group label. Neither sample touches text.
            $sampleX = if ($id -eq 0x207) { $bounds.Right + $gap } else { $bounds.X + [int]($bounds.Width / 2) }
            $sampleY = if ($id -eq 0x207) { $bounds.Y + [int]($bounds.Height / 2) } else { $bounds.Y - $gap }
            $background = $Image.GetPixel($sampleX, $sampleY)
            $counts = Get-ProbeButtonPixels $Image $icon $bounds $background $(if ($regionType -ne 0) { $region } else { [IntPtr]::Zero })
            if ($counts.transparentPixelsChecked -lt 15 -or $counts.backgroundMismatches -gt 0) {
                throw "Icon button $id background differs for $Name ($State): $($counts.backgroundMismatches) of $($counts.transparentPixelsChecked) transparent pixels"
            }
            $buttons += [ordered]@{id=$id; asset=$asset; backgroundRgb=@([int]$background.R,[int]$background.G,[int]$background.B);
                transparentPixelsChecked=$counts.transparentPixelsChecked; backgroundMismatches=$counts.backgroundMismatches}
        } finally {
            $icon.Dispose()
            [void][QuickPasteProbe]::DeleteObject($region)
        }
    }
    if ($buttons.Count -lt 2) { throw "Expected both bottom icon buttons for $Name" }
    $script:probeResults.Add([ordered]@{name="buttons-$Name"; state=$State; actualDpi=$dpi; buttons=$buttons})
}

function Test-ButtonStates([IntPtr]$Window, [string]$Name) {
    $buttons = @(0x205,0x210,0x207 | ForEach-Object { [QuickPasteProbe]::GetDlgItem($Window, $_) } |
        Where-Object { $_ -ne [IntPtr]::Zero -and [QuickPasteProbe]::IsWindowVisible($_) })
    $region = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
    $regionType = [QuickPasteProbe]::GetWindowRgn($Window, $region)
    try {
        foreach ($state in 'hover', 'pressed', 'restored') {
            foreach ($button in $buttons) {
                if ($state -eq 'hover') { [void][QuickPasteProbe]::SendMessage($button, 0x2A1, 0, 0) } # WM_MOUSEHOVER
                elseif ($state -eq 'pressed') {
                    [void][QuickPasteProbe]::SendMessage($button, 0xF3, 1, 0) # BM_SETSTATE changes appearance without a command
                    if (([QuickPasteProbe]::SendMessage($button, 0xF2, 0, 0).ToInt32() -band 4) -eq 0) { throw 'Button did not enter its pressed state' }
                } else {
                    [void][QuickPasteProbe]::SendMessage($button, 0xF3, 0, 0)
                    [void][QuickPasteProbe]::SendMessage($button, 0x2A3, 0, 0) # WM_MOUSELEAVE
                }
            }
            Start-Sleep -Milliseconds 60
            $image = Save-ProbeImage $Window "buttons-$Name-$state" $(if ($regionType -eq 3) { $region } else { [IntPtr]::Zero })
            try { Test-ButtonBackground $Window $image $Name $state } finally { $image.Dispose() }
        }
    } finally {
        foreach ($button in $buttons) {
            [void][QuickPasteProbe]::SendMessage($button, 0xF3, 0, 0)
            [void][QuickPasteProbe]::SendMessage($button, 0x2A3, 0, 0)
        }
        [void][QuickPasteProbe]::DeleteObject($region)
    }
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
                Test-ButtonBackground $Window $image $Name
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
                    ($script:probeResults | Where-Object { $_.name -eq $Name } | Select-Object -Last 1).borderPixelsChecked = $checked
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

function Test-ResizeSequence([IntPtr]$Window, [IntPtr]$List, [int]$Radius) {
    if (([QuickPasteProbe]::GetWindowStyle($Window, -16) -band 0x02000000) -eq 0 -or
        ([QuickPasteProbe]::SendMessage($List, 0x1037, 0, 0).ToInt64() -band 0x10000) -eq 0) {
        throw 'Expected clipped child painting and buffered list rendering'
    }
    for ($frame = 0; $frame -lt 40; ++$frame) {
        $offset = if ($frame -lt 20) { $frame } else { 39 - $frame }
        if (-not [QuickPasteProbe]::MoveWindow($Window, 10, 10, (340 + 4 * $offset), (270 + 10 * $offset), $true)) {
            throw 'Repeated resize failed'
        }
        Start-Sleep -Milliseconds 15
        if ($frame -in 0, 19, 39) {
            (Save-ProbeImage $Window "resize-frame-$frame").Dispose()
        }
    }
    Test-PopupSize $Window 420 540 $Radius 'resize-final'
    $script:probeResults.Add([ordered]@{name='resize-sequence'; moves=40; childClipping=$true; listDoubleBuffer=$true;
        coverage='Repeated real resize and final geometry/border checks. PrintWindow forces painting; captures do not prove the absence of visible flicker during physical dragging.'})
}

function Open-ProbeGroupTree([IntPtr]$Popup, [int]$ProcessId) {
    $button = [QuickPasteProbe]::GetDlgItem($Popup, 0x205)
    [void][QuickPasteProbe]::PostMessage($button, 0xF5, 0, 0) # BM_CLICK
    $limit = [DateTime]::UtcNow.AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 100
        $trees = @([QuickPasteProbe]::ProcessWindows($ProcessId) | Where-Object { [QuickPasteProbe]::WindowClass($_) -eq 'SysTreeView32' })
        if ([DateTime]::UtcNow -gt $limit) { throw 'Group popup did not open' }
    } until ($trees.Count -eq 1)
    return $trees[0]
}

function Test-GroupPanel([IntPtr]$Popup, [IntPtr]$List, [int]$ProcessId, [int]$Radius, [string]$Name) {
    $tree = Open-ProbeGroupTree $Popup $ProcessId
    $actual = [QuickPasteProbe]::CreateRectRgn(0, 0, 0, 0)
    $expected = [IntPtr]::Zero
    try {
        $bounds = Get-ProbeRect $tree
        $dpi = [QuickPasteProbe]::GetDpiForWindow($tree)
        $radiusPixels = [int][math]::Floor($Radius * $dpi / 96 + 0.5)
        $expected = [QuickPasteProbe]::CreateRoundRectRgn(0, 0, $bounds.Right - $bounds.Left + 1, $bounds.Bottom - $bounds.Top + 1, 2 * $radiusPixels, 2 * $radiusPixels)
        $regionType = [QuickPasteProbe]::GetWindowRgn($tree, $actual)
        if (($radiusPixels -eq 0 -and $regionType -ne 0) -or
            ($radiusPixels -gt 0 -and ($regionType -ne 3 -or -not [QuickPasteProbe]::EqualRgn($actual, $expected)))) {
            throw 'Group popup does not follow the configured corner radius'
        }
        $listFont = [QuickPasteProbe]::ReadFont($List)
        $treeFont = [QuickPasteProbe]::ReadFont($tree)
        foreach ($field in 'Height','Width','Escapement','Orientation','Weight','Italic','Underline','StrikeOut','CharSet','OutPrecision','ClipPrecision','Quality','PitchAndFamily','FaceName') {
            if ($listFont.$field -ne $treeFont.$field) { throw "Group font differs from list font: $field" }
        }
        if ($Name -eq 'custom-font' -and ($treeFont.FaceName -ne 'Consolas' -or $treeFont.Weight -ne 500 -or
            $treeFont.Height -ne -[int][math]::Floor(20 * $dpi / 96 + 0.5))) {
            throw 'The configured custom list font was not loaded'
        }
        $style = [QuickPasteProbe]::GetWindowStyle($tree, -16)
        $extended = [QuickPasteProbe]::SendMessage($tree, 0x112D, 0, 0).ToInt64() # TVM_GETEXTENDEDSTYLE
        $rowHeight = [QuickPasteProbe]::SendMessage($tree, 0x111C, 0, 0).ToInt32() # TVM_GETITEMHEIGHT
        $indent = [QuickPasteProbe]::SendMessage($tree, 0x1106, 0, 0).ToInt32() # TVM_GETINDENT
        if (($style -band 2) -ne 0 -or ($extended -band 4) -eq 0 -or $rowHeight -lt [int](30 * $dpi / 96) -or $indent -lt [int](24 * $dpi / 96)) {
            throw 'Group hierarchy has legacy lines, missing buffering or undersized spacing'
        }
        if ([QuickPasteProbe]::SendMessage($tree, 0x1105, 0, 0).ToInt32() -ne 4) { throw 'Expected three synthetic groups and the no-group root' } # TVM_GETCOUNT
        $root = [QuickPasteProbe]::SendMessage($tree, 0x110A, 0, 0) # TVGN_ROOT
        $project = [QuickPasteProbe]::SendMessage($tree, 0x110A, 4, $root) # TVGN_CHILD
        [void][QuickPasteProbe]::SendMessage($tree, 0x110B, 9, $project) # TVGN_CARET
        [void][QuickPasteProbe]::SendMessage($tree, 0x1102, 1, $project) # TVE_COLLAPSE
        $itemRect = [QuickPasteProbe]::TreeTextRect($tree, $project, $ProcessId)
        # HIMAGELIST is process-local: never pass the target's handle to comctl32 here.
        # The folder glyph ranges from 20 to 28 logical pixels. Aim at the
        # center of the enlarged chevron target using the middle of that range.
        $x = [math]::Max(0, $itemRect.Left - [int][math]::Floor(34 * $dpi / 96 + 0.5) - [int]($indent / 2))
        $y = [int](($itemRect.Top + $itemRect.Bottom) / 2)
        $point = [IntPtr](($y -shl 16) -bor ($x -band 0xFFFF))
        [void][QuickPasteProbe]::SendMessage($tree, 0x201, 1, $point) # WM_LBUTTONDOWN in enlarged chevron target
        [void][QuickPasteProbe]::SendMessage($tree, 0x202, 0, $point)
        if (([QuickPasteProbe]::SendMessage($tree, 0x1127, $project, 0x20).ToInt32() -band 0x20) -eq 0) { throw 'Group chevron click did not expand' } # TVM_GETITEMSTATE
        $image = Save-ProbeImage $tree "groups-$Name-expanded" $(if ($radiusPixels -gt 0) { $actual } else { [IntPtr]::Zero })
        $borderChecked = 0
        try {
            if ($radiusPixels -gt 0) {
                $width, $height = $image.Width, $image.Height
                $border = [int][math]::Floor(2 * $dpi / 96 + 0.5)
                $innerRadius = [math]::Max(0, $radiusPixels - $border)
                $inner = [QuickPasteProbe]::CreateRoundRectRgn($border, $border, $width - $border + 1, $height - $border + 1, 2 * $innerRadius, 2 * $innerRadius)
                try {
                    $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, $width, $height), [Drawing.Imaging.ImageLockMode]::ReadOnly, $image.PixelFormat)
                    try {
                        $pixels = [byte[]]::new($locked.Stride * $height)
                        [Runtime.InteropServices.Marshal]::Copy($locked.Scan0, $pixels, 0, $pixels.Length)
                        $borderChecked, $mismatches = [QuickPasteProbe]::CheckBorder($pixels, $locked.Stride, $width, $height, $radiusPixels, $actual, $inner)
                    } finally { $image.UnlockBits($locked) }
                    if ($borderChecked -eq 0 -or $mismatches -gt 0) { throw "Discontinuous group popup border for $($Name): $mismatches of $borderChecked pixels differ" }
                } finally { [void][QuickPasteProbe]::DeleteObject($inner) }
            }
        } finally { $image.Dispose() }
        [void][QuickPasteProbe]::SendMessage($tree, 0x100, 0x25, 0) # VK_LEFT collapses selected project
        if (([QuickPasteProbe]::SendMessage($tree, 0x1127, $project, 0x20).ToInt32() -band 0x20) -ne 0) { throw 'Keyboard left did not collapse the group' }
        (Save-ProbeImage $tree "groups-$Name-collapsed" $(if ($radiusPixels -gt 0) { $actual } else { [IntPtr]::Zero })).Dispose()
        [void][QuickPasteProbe]::SendMessage($tree, 0x100, 0x27, 0) # VK_RIGHT expands selected project
        if (([QuickPasteProbe]::SendMessage($tree, 0x1127, $project, 0x20).ToInt32() -band 0x20) -eq 0) { throw 'Keyboard right did not expand the group' }
        $design = [QuickPasteProbe]::SendMessage($tree, 0x110A, 4, $project)
        $pending = [QuickPasteProbe]::SendMessage($tree, 0x110A, 4, $design)
        if ($design -eq [IntPtr]::Zero -or $pending -eq [IntPtr]::Zero) { throw 'Nested groups are missing' }
        [void][QuickPasteProbe]::SendMessage($tree, 0x1102, 2, $design) # TVE_EXPAND
        [void][QuickPasteProbe]::SendMessage($tree, 0x110B, 9, $pending)
        (Save-ProbeImage $tree "groups-$Name-nested" $(if ($radiusPixels -gt 0) { $actual } else { [IntPtr]::Zero })).Dispose()
        [void][QuickPasteProbe]::PostMessage($tree, 0x100, 0x0D, 0) # VK_RETURN enters nested group
        $limit = [DateTime]::UtcNow.AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 100
            $count = [QuickPasteProbe]::SendMessage($List, 0x1004, 0, 0).ToInt32()
            if ([DateTime]::UtcNow -gt $limit) { throw 'Nested group selection did not show its one synthetic clip' }
        } until (-not [QuickPasteProbe]::IsWindowVisible($tree) -and $count -eq 1)
        Test-ButtonStates $Popup "groups-$Name-entered"
        $tree = Open-ProbeGroupTree $Popup $ProcessId
        $root = [QuickPasteProbe]::SendMessage($tree, 0x110A, 0, 0)
        [void][QuickPasteProbe]::SendMessage($tree, 0x110B, 9, $root)
        [void][QuickPasteProbe]::PostMessage($tree, 0x100, 0x0D, 0)
        $limit = [DateTime]::UtcNow.AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 100
            $count = [QuickPasteProbe]::SendMessage($List, 0x1004, 0, 0).ToInt32()
            if ([DateTime]::UtcNow -gt $limit) { throw 'Returning from the group did not restore the main list' }
        } until (-not [QuickPasteProbe]::IsWindowVisible($tree) -and $count -eq 11)
        $script:probeResults.Add([ordered]@{name="groups-$Name"; actualDpi=$dpi; radiusPixels=$radiusPixels;
            font=$treeFont; followsListFont=$true; borderPixelsChecked=$borderChecked; rowHeight=$rowHeight; indent=$indent; hierarchyLines=$false; doubleBuffer=$true;
            folderGlyphs='Captured for visual inspection; no cross-process image-list handle is dereferenced';
            mouseExpand=$true; keyboardCollapseExpand=$true; enteredNestedGroup=$true; restoredMainList=$true})
    } finally {
        [void][QuickPasteProbe]::DeleteObject($actual)
        if ($expected -ne [IntPtr]::Zero) { [void][QuickPasteProbe]::DeleteObject($expected) }
        if ([QuickPasteProbe]::IsWindowVisible($tree)) { [void][QuickPasteProbe]::PostMessage($tree, 0x100, 0x1B, 0) }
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
      'LanguageFile=Chinese Simplified', 'DrawThumbnail=0', 'ShowAllClipsInMainList=1', 'ShowGroupsInMainList=0') + $Options | Set-Content -LiteralPath $settings -Encoding Unicode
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
    for group_id, text, parent_id in [(1001, '项目资料', -1), (1002, 'Design notes', 1001), (1003, '待处理', 1002)]:
        db.execute('''INSERT INTO Main (lID,mText,lDate,bIsGroup,lParentID,clipOrder,stickyClipOrder)
                      VALUES (?,?,?,1,?,0,-2147483647)''', (group_id, text, int(time.time()), parent_id))
    moved = db.execute('UPDATE Main SET lParentID=1003 WHERE mText=? AND bIsGroup=0', ('More clips',))
    assert moved.rowcount == 1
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
        if ($Name -in 'default', 'square', 'colored-theme') { Test-ButtonStates $wnd $Name }
        if ($Name -eq 'default') {
            Test-ResizeSequence $wnd $list $Radius
            Test-AdvancedLocalization $wnd $app.Id
            Start-Sleep -Milliseconds 300
        }
        if ($Name -in 'default', 'square', 'custom-font') { Test-GroupPanel $wnd $list $app.Id $Radius $Name }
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
    [void](Test-QuickPaste 'custom-font' 12 @('[DisplayFont6]', 'FaceName=Consolas', 'Height=-20', 'Weight=500', 'CharSet=1', 'Quality=5'))
    [void](Test-QuickPaste 'colored-theme' 12 @('Theme2=Selenized Dark'))
} finally {
    [ordered]@{environment='Isolated GitHub-hosted Windows'; dpiCoverage='Actual runner DPI only; no fabricated WM_DPICHANGED. Real high-DPI startup and monitor migration require physical-machine testing.';
        checks=$script:probeResults} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath 'checks/window-checks.json' -Encoding utf8
}
