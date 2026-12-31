# Run only on a clean GitHub-hosted Windows runner. Never use a desktop user's Ditto instance.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    (Get-Process -Name Ditto -ErrorAction SilentlyContinue)) { throw 'Expected an isolated GitHub runner' }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class QuickPasteProbe {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string name, IntPtr title);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd, int id);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool paint);
    [DllImport("user32.dll")] public static extern int GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern int GetWindowRgn(IntPtr hwnd, IntPtr region);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int dx, int dy);
    [DllImport("gdi32.dll")] public static extern bool EqualRgn(IntPtr a, IntPtr b);
    [DllImport("gdi32.dll")] public static extern int SelectClipRgn(IntPtr dc, IntPtr region);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
}
'@

function Test-PopupSize([IntPtr]$Window, [int]$Width, [int]$Height, [int]$Radius, [string]$Name) {
    if (-not [QuickPasteProbe]::MoveWindow($Window, 10, 10, $Width, $Height, $true)) { throw 'Resize failed' }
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
        Write-Host "Verified window at $Width x $Height, $dpi DPI, radius $r px"
        if ($Name) {
            # Capture only the test window, never the runner's desktop.
            $image = [Drawing.Bitmap]::new($Width, $Height, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $graphics = [Drawing.Graphics]::FromImage($image)
            $graphics.Clear([Drawing.Color]::SlateGray)
            $dc = $graphics.GetHdc()
            try {
                if ($type -eq 3) { [void][QuickPasteProbe]::SelectClipRgn($dc, $actual) }
                if (-not [QuickPasteProbe]::PrintWindow($Window, $dc, 2)) { throw 'Window capture failed' }
            } finally { $graphics.ReleaseHdc($dc); $graphics.Dispose() }
            $image.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
            $image.Dispose()
        }
    } finally {
        [void][QuickPasteProbe]::DeleteObject($actual)
        [void][QuickPasteProbe]::DeleteObject($expected)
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
        Test-PopupSize $wnd 340 270 $Radius ''
        Test-PopupSize $wnd 420 540 $Radius $Name
        # LVM_GETCOUNTPERPAGE reports how many complete rows fit in the list.
        $rows = [QuickPasteProbe]::SendMessage($list, 0x1028, 0, 0).ToInt32()
        if ($rows -le 0) { throw "No complete rows visible for $Name" }
        Write-Host "$Name fits $rows full rows"
        return $rows
    } finally {
        if (!$app.HasExited) {
            Start-Process $exe -ArgumentList '/Exit' -WorkingDirectory $dir -WindowStyle Hidden -Wait
            if (!$app.WaitForExit(5000)) { $app.Kill() }
        }
    }
}

New-Item -ItemType Directory -Path checks -Force | Out-Null
$defaultRows = Test-QuickPaste 'default' 12 @()
$squareRows = Test-QuickPaste 'square' 0 @('QuickPasteCornerRadius=0', 'FirstTenHotKeysFontSize=14', 'ShowIfClipWasPasted=0')
$singleLine = @('QuickPasteCornerRadius=24', 'FirstTenHotKeysFontSize=24', 'LinesPerRow=1')
$largeRows = Test-QuickPaste 'large' 24 $singleLine
$hiddenRows = Test-QuickPaste 'hidden' 24 ($singleLine + 'ShowTextForFirstTenHotKeys=0')
if ($defaultRows -ne $squareRows -or $largeRows -ge $hiddenRows) {
    throw 'Unexpected row height when changing or hiding the shortcut digits'
}
