# Run only on a clean GitHub-hosted Windows runner. Never use a desktop user's Ditto instance.
param([switch]$DefinitionsOnly)

$ErrorActionPreference = 'Stop'
if (!$DefinitionsOnly) {
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
        (Get-Process -Name Ditto -ErrorAction SilentlyContinue)) { throw 'Expected an isolated GitHub runner' }
    # Enable read-only paint counters only in these disposable test processes.
    $env:DITTO_QUICK_PASTE_PROBE = '1'
    $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC = $null
}

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
public static class QuickPasteProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct ScrollInfo {
        public uint Size, Mask; public int Minimum, Maximum; public uint Page; public int Position, TrackPosition;
    }
    public sealed class ScrollInfoSample {
        public bool Succeeded; public int Win32Error; public ScrollInfo Info;
    }
    [DllImport("user32.dll", SetLastError=true)] static extern bool GetScrollInfo(IntPtr window, int bar, ref ScrollInfo info);
    public static ScrollInfoSample ReadScrollInfo(IntPtr window, int bar) {
        ScrollInfo info = new ScrollInfo { Size=(uint)Marshal.SizeOf(typeof(ScrollInfo)), Mask=0x17 };
        bool succeeded = GetScrollInfo(window, bar, ref info);
        return new ScrollInfoSample { Succeeded=succeeded, Win32Error=succeeded ? 0 : Marshal.GetLastWin32Error(), Info=info };
    }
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
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent, IntPtr child);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageTimeoutW", SetLastError=true)]
    static extern IntPtr ReadTextTimeout(IntPtr hwnd, int msg, IntPtr wp, System.Text.StringBuilder text, uint flags, uint timeout, out IntPtr result);
    public static string ReadTextBounded(IntPtr window, string operation) {
        IntPtr length = SendMessageBounded(window, 0xE, IntPtr.Zero, IntPtr.Zero, operation + " length"), result;
        if (length.ToInt64() < 0 || length.ToInt64() > 4096) throw new InvalidOperationException("Unexpected isolated control text length");
        var text = new System.Text.StringBuilder(length.ToInt32() + 1);
        if (ReadTextTimeout(window, 0xD, (IntPtr)text.Capacity, text, 0x23, 2000, out result) == IntPtr.Zero)
            throw new InvalidOperationException("Timed out or failed during " + operation);
        return text.ToString();
    }
    public static void RequireWindow(IntPtr window, uint processId, string operation) {
        uint owner;
        if (window == IntPtr.Zero || !IsWindow(window) || !IsWindowVisible(window) ||
            GetWindowThreadProcessId(window, out owner) == 0 || owner != processId)
            throw new InvalidOperationException("Invalid, hidden, or foreign HWND during " + operation + "; HWND=" + window);
    }
    public static void PostChecked(IntPtr window, uint processId, int message, IntPtr wp, IntPtr lp, string operation) {
        RequireWindow(window, processId, operation);
        if (!PostMessage(window, message, wp, lp)) throw new InvalidOperationException("Cannot queue " + operation);
    }
    public static void ActivateChecked(IntPtr window, uint processId) {
        RequireWindow(window, processId, "activate isolated window");
        SetForegroundWindow(window);
        Thread.Sleep(80);
        if (GetForegroundWindow() != window) throw new InvalidOperationException("Isolated window did not become foreground; HWND=" + window);
    }
    public static IntPtr UniqueVisibleEdit(IntPtr grid, uint processId) {
        var edits = new List<IntPtr>();
        EnumChildWindows(grid, (hwnd, data) => { if (WindowClass(hwnd) == "Edit" && IsWindowVisible(hwnd)) edits.Add(hwnd); return true; }, IntPtr.Zero);
        if (edits.Count == 0) return IntPtr.Zero;
        if (edits.Count != 1) throw new InvalidOperationException("Expected one native color Edit, found " + edits.Count);
        RequireWindow(edits[0], processId, "find native color Edit");
        return edits[0];
    }
    [StructLayout(LayoutKind.Sequential)] struct GuiThreadInfo {
        public uint Size, Flags; public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret; public Rect CaretRect;
    }
    public sealed class GuiFocusSnapshot {
        public uint ThreadId, ProcessId; public long ActiveWindow, FocusWindow;
    }
    [DllImport("user32.dll", SetLastError=true)] static extern bool GetGUIThreadInfo(uint threadId, ref GuiThreadInfo info);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr window);
    public static GuiFocusSnapshot ReadGuiFocus(IntPtr window) {
        uint process; uint thread = GetWindowThreadProcessId(window, out process);
        if (thread == 0) throw new InvalidOperationException("Cannot read isolated control GUI thread");
        var info = new GuiThreadInfo { Size=(uint)Marshal.SizeOf(typeof(GuiThreadInfo)) };
        // This system snapshot never sends a message into the target GUI thread.
        if (!GetGUIThreadInfo(thread, ref info))
            throw new InvalidOperationException("Cannot read isolated GUI thread focus; Win32=" + Marshal.GetLastWin32Error());
        return new GuiFocusSnapshot { ThreadId=thread, ProcessId=process, ActiveWindow=info.Active.ToInt64(), FocusWindow=info.Focus.ToInt64() };
    }
    public sealed class FramePixelArea {
        public string Name; public Rect Rect; public int Area, ExactPixels, MismatchedPixels;
    }
    public sealed class SearchFramePixelSample { public FramePixelArea[] Sides, Bands; }
    static FramePixelArea MeasureFrameArea(byte[] pixels, int stride, int width, int height, string name, Rect area, int color) {
        int count=CountExactColorRect(pixels,stride,width,height,area,color);
        int total=(area.Right-area.Left)*(area.Bottom-area.Top);
        return new FramePixelArea { Name=name, Rect=area, Area=total, ExactPixels=count, MismatchedPixels=total-count };
    }
    public static SearchFramePixelSample MeasureSearchFramePixels(byte[] pixels, int stride, int width, int height, Rect outer, Rect client, int border, int borderColor, int bandColor) {
        if (border < 1 || outer.Left < 0 || outer.Top < 0 || outer.Right > width || outer.Bottom > height ||
            outer.Right-outer.Left <= 2*border || outer.Bottom-outer.Top <= 2*border ||
            client.Left != outer.Left+border || client.Right != outer.Right-border ||
            client.Top < outer.Top+border || client.Bottom > outer.Bottom-border || client.Bottom <= client.Top)
            throw new InvalidOperationException("Invalid complete search frame/client geometry");
        var sides=new List<FramePixelArea>(); var bands=new List<FramePixelArea>();
        sides.Add(MeasureFrameArea(pixels,stride,width,height,"top",new Rect { Left=outer.Left,Top=outer.Top,Right=outer.Right,Bottom=outer.Top+border },borderColor));
        sides.Add(MeasureFrameArea(pixels,stride,width,height,"right",new Rect { Left=outer.Right-border,Top=outer.Top+border,Right=outer.Right,Bottom=outer.Bottom-border },borderColor));
        sides.Add(MeasureFrameArea(pixels,stride,width,height,"bottom",new Rect { Left=outer.Left,Top=outer.Bottom-border,Right=outer.Right,Bottom=outer.Bottom },borderColor));
        sides.Add(MeasureFrameArea(pixels,stride,width,height,"left",new Rect { Left=outer.Left,Top=outer.Top+border,Right=outer.Left+border,Bottom=outer.Bottom-border },borderColor));
        if (client.Top > outer.Top+border) bands.Add(MeasureFrameArea(pixels,stride,width,height,"top",new Rect { Left=client.Left,Top=outer.Top+border,Right=client.Right,Bottom=client.Top },bandColor));
        if (client.Bottom < outer.Bottom-border) bands.Add(MeasureFrameArea(pixels,stride,width,height,"bottom",new Rect { Left=client.Left,Top=client.Bottom,Right=client.Right,Bottom=outer.Bottom-border },bandColor));
        return new SearchFramePixelSample { Sides=sides.ToArray(), Bands=bands.ToArray() };
    }
    public sealed class SearchFrameClipSample { public int ParentRegionType, SearchRegionType, SampledPixels, ClippedPixels; }
    public static SearchFrameClipSample CheckSearchFrameClipping(IntPtr popup, IntPtr search, Rect popupBounds, Rect searchBounds, FramePixelArea[] areas) {
        IntPtr parentRegion=CreateRectRgn(0,0,0,0), searchRegion=CreateRectRgn(0,0,0,0);
        try {
            var sample=new SearchFrameClipSample { ParentRegionType=GetWindowRgn(popup,parentRegion), SearchRegionType=GetWindowRgn(search,searchRegion) };
            foreach (var area in areas) for (int y=area.Rect.Top;y<area.Rect.Bottom;y++) for (int x=area.Rect.Left;x<area.Rect.Right;x++) {
                sample.SampledPixels++;
                int screenX=popupBounds.Left+x, screenY=popupBounds.Top+y;
                if ((sample.ParentRegionType>0 && !PtInRegion(parentRegion,x,y)) ||
                    (sample.SearchRegionType>0 && !PtInRegion(searchRegion,screenX-searchBounds.Left,screenY-searchBounds.Top))) sample.ClippedPixels++;
            }
            return sample;
        } finally { DeleteObject(parentRegion);DeleteObject(searchRegion); }
    }

    public sealed class ColorValueTarget {
        public Rect Swatch; public int ExactPixels, CandidateCount; public Point GridClientPoint;
    }
    public static ColorValueTarget FindColorValueTarget(byte[] pixels, int stride, int width, int height, Rect grid, int color, int dpi) {
        int left=Math.Max(0,grid.Left), top=Math.Max(0,grid.Top), right=Math.Min(width,grid.Right), bottom=Math.Min(height,grid.Bottom);
        if (pixels.Length < stride * height || stride < width * 3 || left >= right || top >= bottom)
            throw new InvalidOperationException("Invalid native property-grid sample");
        bool[] visited=new bool[width*height]; var candidates=new List<ColorValueTarget>();
        int minimum=Math.Max(3,(int)Math.Floor(6*dpi/96.0)), maximum=(int)Math.Floor(32*dpi/96.0+0.5);
        for(int y=top;y<bottom;y++) for(int x=left;x<right;x++) {
            int seed=y*width+x, offset=y*stride+x*3;
            if(visited[seed] || pixels[offset] != ((color>>16)&255) || pixels[offset+1] != ((color>>8)&255) || pixels[offset+2] != (color&255)) continue;
            var queue=new Queue<int>();queue.Enqueue(seed);visited[seed]=true;
            int minX=x,maxX=x,minY=y,maxY=y,count=0;
            while(queue.Count>0) {
                int current=queue.Dequeue(), cx=current%width,cy=current/width;count++;
                minX=Math.Min(minX,cx);maxX=Math.Max(maxX,cx);minY=Math.Min(minY,cy);maxY=Math.Max(maxY,cy);
                int[] neighbors={current-1,current+1,current-width,current+width};
                foreach(int next in neighbors) {
                    int nx=next%width,ny=next/width;
                    if(next<0 || nx<left || nx>=right || ny<top || ny>=bottom || Math.Abs(nx-cx)+Math.Abs(ny-cy)!=1 || visited[next]) continue;
                    int at=ny*stride+nx*3;
                    if(pixels[at] != ((color>>16)&255) || pixels[at+1] != ((color>>8)&255) || pixels[at+2] != (color&255)) continue;
                    visited[next]=true;queue.Enqueue(next);
                }
            }
            int w=maxX-minX+1,h=maxY-minY+1;
            if(w>=minimum && h>=minimum && w<=maximum && h<=maximum && Math.Abs(w-h)<=Math.Max(2,dpi/96) && count>=w*h*0.9)
                candidates.Add(new ColorValueTarget{Swatch=new Rect{Left=minX,Top=minY,Right=maxX+1,Bottom=maxY+1},ExactPixels=count});
        }
        if(candidates.Count!=1) throw new InvalidOperationException("Expected one exact native marker-color swatch, found " + candidates.Count);
        ColorValueTarget target=candidates[0];target.CandidateCount=candidates.Count;
        int swatchWidth=target.Swatch.Right-target.Swatch.Left;
        int clickX=target.Swatch.Right+2*swatchWidth,clickY=(target.Swatch.Top+target.Swatch.Bottom)/2;
        if(clickX>=right-(int)Math.Floor(24*dpi/96.0+0.5)) throw new InvalidOperationException("Native marker-color text cell is too narrow");
        target.GridClientPoint=new Point{X=clickX-grid.Left,Y=clickY-grid.Top};
        return target;
    }
    public static ColorValueTarget OpenColorValue(IntPtr dialog, IntPtr grid, uint processId, int color) {
        RequireWindow(dialog,processId,"locate color dialog");RequireWindow(grid,processId,"locate native color grid");
        if(!IsChild(dialog,grid)) throw new InvalidOperationException("Color grid is not a child of its dialog");
        ActivateChecked(dialog,processId);
        DesktopFrame sample=CaptureWindowColors(dialog,grid);Rect outer,client;Point origin=new Point();
        if(!GetWindowRect(dialog,out outer) || !GetClientRect(grid,out client) || !ClientToScreen(grid,ref origin))
            throw new InvalidOperationException("Cannot locate native color value cell");
        Rect relative=new Rect{Left=origin.X-outer.Left,Top=origin.Y-outer.Top,Right=origin.X-outer.Left+client.Right,Bottom=origin.Y-outer.Top+client.Bottom};
        ColorValueTarget target=FindColorValueTarget(sample.WindowNativePixels,sample.WindowStride,sample.WindowWidth,sample.WindowHeight,relative,color,GetDpiForWindow(grid));
        RequireWindow(dialog,processId,"click live native color dialog");RequireWindow(grid,processId,"click live native color grid");
        PostClick(grid,target.GridClientPoint.X,target.GridClientPoint.Y);
        return target;
    }
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd, int id);
    public static IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp) {
        return SendMessageBounded(hwnd, msg, wp, lp, "query isolated native control");
    }
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp);
    public static IntPtr SendText(IntPtr hwnd, int msg, IntPtr wp, string text) {
        IntPtr result;
        if (SendTextTimeout(hwnd, msg, wp, text, 0x23, 2000, out result) == IntPtr.Zero)
            throw new InvalidOperationException("Timed out or failed sending isolated control text; HWND=" + hwnd + ", Win32=" + Marshal.GetLastWin32Error());
        return result;
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageTimeoutW", SetLastError=true)]
    static extern IntPtr SendMessageTimeout(IntPtr hwnd, int msg, IntPtr wp, IntPtr lp, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageTimeoutW", SetLastError=true)]
    static extern IntPtr SendTextTimeout(IntPtr hwnd, int msg, IntPtr wp, string text, uint flags, uint timeout, out IntPtr result);
    public static IntPtr SendMessageBounded(IntPtr window, int message, IntPtr wp, IntPtr lp, string operation) {
        IntPtr result;
        if (SendMessageTimeout(window, message, wp, lp, 0x23, 2000, out result) == IntPtr.Zero)
            throw new InvalidOperationException("Timed out or failed during " + operation + "; WM=" + message.ToString("X") + ", HWND=" + window + ", Win32=" + Marshal.GetLastWin32Error());
        return result;
    }
    public static void SendTextBounded(IntPtr window, string text, string operation) {
        IntPtr result;
        if (SendTextTimeout(window, 0xC, IntPtr.Zero, text, 0x23, 2000, out result) == IntPtr.Zero)
            throw new InvalidOperationException("Timed out or failed during " + operation + "; HWND=" + window + ", Win32=" + Marshal.GetLastWin32Error());
    }
    public static void PostClick(IntPtr window, int x, int y) {
        IntPtr point = (IntPtr)((y << 16) | (x & 0xffff));
        // A native control can pump a mouse-tracking loop inside button-down.
        // Queue the matching button-up before waiting for any control response.
        if (!PostMessage(window, 0x201, (IntPtr)1, point) || !PostMessage(window, 0x202, IntPtr.Zero, point))
            throw new InvalidOperationException("Cannot queue a complete isolated-control click");
    }
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool paint);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr GetProp(IntPtr hwnd, string name);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    public sealed class CursorSample {
        public Point Requested, Actual; public long TargetWindow, HitWindow;
    }
    public static Point ReadCursor() {
        Point point;
        if (!GetCursorPos(out point)) throw new InvalidOperationException("Cannot read the isolated runner cursor");
        return point;
    }
    public static Point CursorTarget(Rect bounds) {
        if (bounds.Right <= bounds.Left || bounds.Bottom <= bounds.Top) throw new InvalidOperationException("Cannot target an empty control");
        return new Point { X = bounds.Left + (bounds.Right - bounds.Left) / 2, Y = bounds.Top + (bounds.Bottom - bounds.Top) / 2 };
    }
    public static void RestoreCursor(Point point) {
        if (!SetCursorPos(point.X, point.Y)) throw new InvalidOperationException("Cannot restore the isolated runner cursor");
        Point actual = ReadCursor();
        if (actual.X != point.X || actual.Y != point.Y) throw new InvalidOperationException("Restored isolated cursor was clamped or moved");
    }
    public static CursorSample MoveCursorToWindow(IntPtr window) {
        Rect bounds;
        if (!GetWindowRect(window, out bounds)) throw new InvalidOperationException("Cannot locate the isolated cursor target");
        Point requested = CursorTarget(bounds);
        if (!SetCursorPos(requested.X, requested.Y)) throw new InvalidOperationException("Cannot move to the isolated cursor target");
        Thread.Sleep(80); // Let real WM_MOUSEMOVE/WM_MOUSELEAVE and hover layout finish.
        Point actual = ReadCursor();
        IntPtr hit = WindowFromPoint(actual);
        if (actual.X != requested.X || actual.Y != requested.Y || hit != window)
            throw new InvalidOperationException("Isolated cursor target mismatch: requested=" + requested.X + "," + requested.Y +
                "; actual=" + actual.X + "," + actual.Y + "; target HWND=" + window + "; hit HWND=" + hit);
        return new CursorSample { Requested = requested, Actual = actual, TargetWindow = window.ToInt64(), HitWindow = hit.ToInt64() };
    }

    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] inputs, int size);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", SetLastError=true)]
    static extern bool ReadSystemParameter(uint action, uint parameter, out int value, uint flags);
    [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", SetLastError=true)]
    static extern bool ReadWorkArea(uint action, uint parameter, out Rect value, uint flags);
    [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", SetLastError=true)]
    static extern bool WriteSystemParameter(uint action, uint parameter, IntPtr value, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool GdiFlush();
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BitmapInfo info, uint usage, out IntPtr bits, IntPtr section, uint offset);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr dest, int x, int y, int w, int h, IntPtr source, int sx, int sy, uint operation);
    [DllImport("gdi32.dll")] static extern bool StretchBlt(IntPtr dest, int x, int y, int w, int h, IntPtr source, int sx, int sy, int sw, int sh, uint operation);
    [StructLayout(LayoutKind.Sequential)] struct MouseInput { public int X, Y; public uint Data, Flags, Time; public UIntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] struct Input { public uint Type; public MouseInput Mouse; }
    [StructLayout(LayoutKind.Sequential)] struct BitmapInfo {
        public uint Size; public int Width, Height; public ushort Planes, BitCount;
        public uint Compression, SizeImage; public int XPelsPerMeter, YPelsPerMeter; public uint ClrUsed, ClrImportant;
    }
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
    [StructLayout(LayoutKind.Sequential, CharSet=System.Runtime.InteropServices.CharSet.Unicode)] public struct RichEditFormat {
        public uint Size, Mask, Effects; public int HeightTwips, OffsetTwips, TextColor;
        public byte CharSet, PitchAndFamily;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string FaceName;
        // CHARFORMATW ends at92 bytes, including two padding bytes after FaceName.
        public ushort BasePadding, Weight; public short Spacing; public int BackColor, Locale, Reserved;
        public short Style; public ushort Kerning; public byte UnderlineType, Animation, RevisionAuthor, UnderlineColor;
    }
    public static RichEditFormat ReadRichEditFormat(IntPtr edit, uint processId, bool selection) {
        RequireWindow(edit,processId,"read isolated RichEdit character format");
        if (!WindowClass(edit).StartsWith("RichEdit",StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Character-format target is not the isolated RichEdit");
        int size=Marshal.SizeOf(typeof(RichEditFormat));
        if (size!=116 || Marshal.OffsetOf(typeof(RichEditFormat),"Weight").ToInt32()!=92)
            throw new InvalidOperationException("Unexpected CHARFORMAT2W layout");
        IntPtr process=OpenProcess(0x38,false,processId), buffer=IntPtr.Zero; bool queryMayStillBeRunning=false;
        if (process==IntPtr.Zero) throw new InvalidOperationException("Cannot inspect isolated RichEdit format");
        try {
            byte[] bytes=new byte[size];UIntPtr transferred;
            Array.Copy(BitConverter.GetBytes(size),bytes,4);
            buffer=VirtualAllocEx(process,IntPtr.Zero,(UIntPtr)size,0x3000,4);
            if (buffer==IntPtr.Zero || !WriteProcessMemory(process,buffer,bytes,(UIntPtr)size,out transferred) || transferred.ToUInt64()!=(ulong)size)
                throw new InvalidOperationException("Cannot allocate isolated RichEdit format query");
            queryMayStillBeRunning=true;
            IntPtr mask=SendMessageBounded(edit,0x43A,selection?(IntPtr)1:IntPtr.Zero,buffer,"read actual RichEdit character format");
            queryMayStillBeRunning=false;
            if (!ReadProcessMemory(process,buffer,bytes,(UIntPtr)size,out transferred) || transferred.ToUInt64()!=(ulong)size)
                throw new InvalidOperationException("Cannot read isolated RichEdit character format");
            var pinned=GCHandle.Alloc(bytes,GCHandleType.Pinned);
            try {
                var format=(RichEditFormat)Marshal.PtrToStructure(pinned.AddrOfPinnedObject(),typeof(RichEditFormat));
                if (format.Size!=(uint)size || format.Mask!=unchecked((uint)mask.ToInt64()))
                    throw new InvalidOperationException("RichEdit character-format response is inconsistent");
                return format;
            } finally { pinned.Free(); }
        } finally {
            if (buffer!=IntPtr.Zero && !queryMayStillBeRunning) VirtualFreeEx(process,buffer,UIntPtr.Zero,0x8000);
            CloseHandle(process);
        }
    }
    public sealed class WindowState {
        public long Window, Parent, Owner; public string Class; public int Style, ExtendedStyle;
        public bool Enabled; public Rect Bounds;
    }
    public static WindowState[] VisibleWindowStates(uint processId) {
        var result = new List<WindowState>();
        foreach (IntPtr window in ProcessWindows(processId)) {
            Rect bounds;
            if (!GetWindowRect(window, out bounds)) throw new InvalidOperationException("Cannot inspect isolated top-level window");
            result.Add(new WindowState { Window=window.ToInt64(), Parent=GetParent(window).ToInt64(), Owner=GetWindow(window,4).ToInt64(),
                Class=WindowClass(window), Style=GetWindowStyle(window,-16), ExtendedStyle=GetWindowStyle(window,-20),
                Enabled=IsWindowEnabled(window), Bounds=bounds });
        }
        return result.ToArray();
    }
    public static Rect ListItemRect(IntPtr list, int item, uint expectedProcessId) {
        uint owner; GetWindowThreadProcessId(list,out owner);
        if (owner != expectedProcessId || item < 0) throw new InvalidOperationException("Unexpected preview fixture list");
        IntPtr process=OpenProcess(0x38,false,owner), buffer=IntPtr.Zero; bool queryMayStillBeRunning=false;
        if (process==IntPtr.Zero) throw new InvalidOperationException("Cannot inspect isolated preview list");
        try {
            buffer=VirtualAllocEx(process,IntPtr.Zero,(UIntPtr)16,0x3000,4); byte[] bytes=new byte[16]; UIntPtr transferred;
            // LVM_GETITEMRECT requires RECT.left=LVIR_BOUNDS and a pointer in the receiver.
            if (buffer==IntPtr.Zero || !WriteProcessMemory(process,buffer,bytes,(UIntPtr)16,out transferred) || transferred.ToUInt64()!=16)
                throw new InvalidOperationException("Cannot allocate isolated list rectangle query");
            queryMayStillBeRunning=true;
            IntPtr result=SendMessageBounded(list,0x100E,(IntPtr)item,buffer,"read hovered fixture row rectangle");
            queryMayStillBeRunning=false;
            if (result==IntPtr.Zero || !ReadProcessMemory(process,buffer,bytes,(UIntPtr)16,out transferred) || transferred.ToUInt64()!=16)
                throw new InvalidOperationException("Cannot read hovered fixture row rectangle");
            return new Rect { Left=BitConverter.ToInt32(bytes,0),Top=BitConverter.ToInt32(bytes,4),
                Right=BitConverter.ToInt32(bytes,8),Bottom=BitConverter.ToInt32(bytes,12) };
        } finally {
            if (buffer!=IntPtr.Zero && !queryMayStillBeRunning) VirtualFreeEx(process,buffer,UIntPtr.Zero,0x8000);
            CloseHandle(process);
        }
    }
    public static CursorSample MoveCursorToPoint(IntPtr window, int x, int y) {
        Point requested=new Point { X=x,Y=y };
        var samples=new List<CursorSample>();
        var watch=Stopwatch.StartNew();
        try {
            bool moved=SetCursorPos(x,y);
            uint targetProcess; uint targetThread=GetWindowThreadProcessId(window,out targetProcess);
            do {
                Point actual=ReadCursor(); IntPtr hit=WindowFromPoint(actual);
                var sample=new CursorSample { Requested=requested,Actual=actual,TargetWindow=window.ToInt64(),HitWindow=hit.ToInt64() };
                samples.Add(sample);
                bool positioned=moved && actual.X==x && actual.Y==y;
                if (positioned && (hit==window || IsChild(window,hit))) return sample;
                // WindowFromPoint in this separate process treats the old tip as
                // opaque. Allow its UI thread to route the real move to the list.
                uint hitProcess; uint hitThread=GetWindowThreadProcessId(hit,out hitProcess);
                IntPtr owner=GetWindow(hit,4);
                bool pendingTip=positioned && targetThread!=0 && hitThread==targetThread && hitProcess==targetProcess &&
                    WindowClass(hit)=="tooltips_class32" && (owner==window || IsChild(window,owner) || IsChild(owner,window));
                if (pendingTip && watch.ElapsedMilliseconds<1000) {
                    IntPtr point=new IntPtr(unchecked((y<<16)|(x&0xffff)));
                    IntPtr hitTest;
                    uint remaining=(uint)Math.Max(1,1000-watch.ElapsedMilliseconds);
                    if (SendMessageTimeout(hit,0x84,IntPtr.Zero,point,0x23,remaining,out hitTest)==IntPtr.Zero)
                        throw new InvalidOperationException("Timed out or failed checking passive hover input routing");
                    pendingTip=hitTest.ToInt64()==-1;
                }
                if (!pendingTip || watch.ElapsedMilliseconds>=1000) {
                    throw new InvalidOperationException("Preview pointer was clamped, covered, or outside its isolated target");
                }
                Thread.Sleep(15);
            } while (true);
        } catch (Exception failure) {
            failure.Data["cursorRequested"]=requested;failure.Data["cursorSamples"]=samples.ToArray();
            if (samples.Count>0) failure.Data["cursorMove"]=samples[samples.Count-1];
            failure.Data["cursorWaitMs"]=watch.ElapsedMilliseconds;
            throw;
        } finally { watch.Stop(); }
    }
    public static CursorSample HoverListItem(IntPtr list, int item, uint processId) {
        RequireWindow(list,processId,"hover isolated preview row");
        Rect row=ListItemRect(list,item,processId),client; Point origin=new Point();
        if (!GetClientRect(list,out client) || !ClientToScreen(list,ref origin) || row.Top<0 || row.Bottom>client.Bottom)
            throw new InvalidOperationException("Preview row is not fully visible");
        // Move straight down through the previous tip to exercise passive
        // input routing as well as real row-content replacement.
        return MoveCursorToPoint(list,origin.X+Math.Max(6,row.Left+6),origin.Y+(row.Top+row.Bottom)/2);
    }
    public sealed class PreviewPixelSample {
        public int BackgroundPixels, TextPixels, BorderPixels, BorderMismatches, RegionPixels;
        public int[][] BorderRuns;
    }
    [DllImport("gdi32.dll")] static extern IntPtr CreateSolidBrush(int color);
    [DllImport("gdi32.dll")] static extern bool FrameRgn(IntPtr dc, IntPtr region, IntPtr brush, int width, int height);
    sealed class PreviewFrameMask {
        public bool[] Region, Border; public int RegionPixels; public int[][] BorderRuns;
    }
    static readonly Dictionary<string,PreviewFrameMask> PreviewMasks=new Dictionary<string,PreviewFrameMask>();
    static PreviewFrameMask ReadPreviewFrameMask(int width, int height, int radius, int border) {
        string key=width+":"+height+":"+radius+":"+border;
        lock(PreviewMasks) {
            PreviewFrameMask cached;
            if(PreviewMasks.TryGetValue(key,out cached)) return cached;
            cached=CreatePreviewFrameMask(width,height,radius,border);
            PreviewMasks.Add(key,cached);
            return cached;
        }
    }
    static PreviewFrameMask CreatePreviewFrameMask(int width, int height, int radius, int border) {
        IntPtr outer=radius==0 ? CreateRectRgn(0,0,width,height) : CreateRoundRectRgn(0,0,width+1,height+1,2*radius,2*radius);
        IntPtr extent=CreateRectRgn(0,0,width,height);
        // Build the expected complete rasterized frame in an offscreen DC.
        // No desktop pixels are read while constructing this canonical mask.
        IntPtr memory=CreateCompatibleDC(IntPtr.Zero),bitmap=IntPtr.Zero,previous=IntPtr.Zero,brush=CreateSolidBrush(0xFFFFFF),bits;
        var info=new BitmapInfo { Size=40,Width=width,Height=-height,Planes=1,BitCount=24 };
        int maskStride=(width*3+3)&~3; byte[] mask=new byte[maskStride*height];
        var result=new PreviewFrameMask { Region=new bool[width*height], Border=new bool[width*height] };
        try {
            if(outer==IntPtr.Zero || extent==IntPtr.Zero || CombineRgn(outer,outer,extent,1)==0) throw new InvalidOperationException("Cannot create the canonical preview region");
            bitmap=CreateDIBSection(memory,ref info,0,out bits,IntPtr.Zero,0);
            if (memory==IntPtr.Zero || bitmap==IntPtr.Zero || brush==IntPtr.Zero) throw new InvalidOperationException("Cannot allocate the canonical preview frame mask");
            previous=SelectObject(memory,bitmap);Marshal.Copy(mask,0,bits,mask.Length);
            if (!FrameRgn(memory,outer,brush,border,border)) throw new InvalidOperationException("Cannot rasterize the complete expected preview border");
            GdiFlush();Marshal.Copy(bits,mask,0,mask.Length);
            var runs=new List<int[]>();
            for(int y=0;y<height;y++) {
                int start=-1;
                for(int x=0;x<=width;x++) {
                    bool framed=x<width && mask[y*maskStride+x*3]!=0;
                    if(framed && start<0) start=x;
                    if(!framed && start>=0) { runs.Add(new int[]{y,start,x});start=-1; }
                }
            }
            result.BorderRuns=runs.ToArray();
            for (int y=0;y<height;y++) for(int x=0;x<width;x++) {
                int at=y*width+x;
                result.Region[at]=PtInRegion(outer,x,y);
                result.Border[at]=mask[y*maskStride+x*3]!=0;
                if(result.Region[at]) result.RegionPixels++;
            }
            return result;
        } finally {
            if(previous!=IntPtr.Zero) SelectObject(memory,previous);
            if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);
            if(memory!=IntPtr.Zero) DeleteDC(memory);
            if(brush!=IntPtr.Zero) DeleteObject(brush);
            DeleteObject(outer);DeleteObject(extent);
        }
    }
    public static PreviewPixelSample MeasurePreviewPixels(DesktopFrame frame, int radius, int border, int backgroundColor, int textColor, int borderColor) {
        int width=frame.WindowWidth,height=frame.WindowHeight;
        if (width<=2*border || height<=2*border || radius<0 || border<1 || frame.WindowStride<(width*3) ||
            frame.WindowNativePixels==null || frame.WindowNativePixels.Length<frame.WindowStride*height) throw new InvalidOperationException("Invalid preview pixel geometry");
        PreviewFrameMask mask=ReadPreviewFrameMask(width,height,radius,border);
        var result=new PreviewPixelSample { RegionPixels=mask.RegionPixels, BorderRuns=mask.BorderRuns };
        for (int y=0;y<height;y++) for(int x=0;x<width;x++) {
            int index=y*width+x;
            if(!mask.Region[index]) continue;
            int at=y*frame.WindowStride+x*3;
            int color=frame.WindowNativePixels[at+2] | (frame.WindowNativePixels[at+1]<<8) | (frame.WindowNativePixels[at]<<16);
            if (color==backgroundColor) result.BackgroundPixels++;
            if (color==textColor) result.TextPixels++;
            if (mask.Border[index]) { result.BorderPixels++; if(color!=borderColor) result.BorderMismatches++; }
        }
        return result;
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
        bool queryMayStillBeRunning = false;
        if (process == IntPtr.Zero) throw new InvalidOperationException("Cannot open the test process");
        try {
            buffer = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)16, 0x3000, 4);
            byte[] bytes = new byte[16];
            Array.Copy(BitConverter.GetBytes(item.ToInt64()), bytes, IntPtr.Size);
            UIntPtr transferred;
            if (buffer == IntPtr.Zero || !WriteProcessMemory(process, buffer, bytes, (UIntPtr)16, out transferred) || transferred.ToUInt64() != 16)
                throw new InvalidOperationException("Cannot allocate the test tree's query buffer");
            queryMayStillBeRunning = true;
            IntPtr queried = SendMessage(tree, 0x1104, (IntPtr)1, buffer);
            queryMayStillBeRunning = false;
            if (queried == IntPtr.Zero || !ReadProcessMemory(process, buffer, bytes, (UIntPtr)16, out transferred) || transferred.ToUInt64() != 16)
                throw new InvalidOperationException("Cannot read the test tree's item rectangle");
            return new Rect { Left=BitConverter.ToInt32(bytes, 0), Top=BitConverter.ToInt32(bytes, 4),
                Right=BitConverter.ToInt32(bytes, 8), Bottom=BitConverter.ToInt32(bytes, 12) };
        } finally {
            // A timed-out receiver can still use a WM_USER query pointer. Keep
            // this one page until the disposable process exits in scenario cleanup.
            if (buffer != IntPtr.Zero && !queryMayStillBeRunning) VirtualFreeEx(process, buffer, UIntPtr.Zero, 0x8000);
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
    public static IntPtr FindVisibleEdit(IntPtr window) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(window, (hwnd, data) => { if (WindowClass(hwnd) == "Edit" && IsWindowVisible(hwnd)) { result = hwnd; return false; } return true; }, IntPtr.Zero);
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
    public sealed class FastResizeTrace {
        public long ReadStartTick, ReadEndTick, SequenceBefore, SequenceAfter, Version, Frequency, PublishFailures;
        public long LayoutBegin, LayoutDone, LayoutTick, LayoutWidth, LayoutHeight;
        public long NcDone, NcTick, NcWidth, NcHeight, ClientDone, ClientTick, ClientWidth, ClientHeight;
        public long PositionDone, PositionTick, PositionWidth, PositionHeight;
    }
    public static void ReadFastResizeTrace(IntPtr window, FastResizeTrace trace) {
        // Read once without messaging or retrying. Changed/odd sequences remain
        // evidence of an interrupted publication, not repaired by observation.
        trace.ReadStartTick=Stopwatch.GetTimestamp();
        trace.SequenceBefore=GetProp(window,"Ditto.Probe.ResizeTraceSequence").ToInt64();
        trace.Version=GetProp(window,"Ditto.Probe.ResizeTraceVersion").ToInt64();
        trace.Frequency=GetProp(window,"Ditto.Probe.ResizeTraceFrequency").ToInt64();
        trace.PublishFailures=GetProp(window,"Ditto.Probe.ResizeTracePublishFailures").ToInt64();
        trace.LayoutBegin=GetProp(window,"Ditto.Probe.ResizeTraceLayoutBegin").ToInt64();
        trace.LayoutDone=GetProp(window,"Ditto.Probe.ResizeTraceLayoutDone").ToInt64();
        trace.LayoutTick=GetProp(window,"Ditto.Probe.ResizeTraceLayoutTick").ToInt64();
        trace.LayoutWidth=GetProp(window,"Ditto.Probe.ResizeTraceLayoutWidth").ToInt64();
        trace.LayoutHeight=GetProp(window,"Ditto.Probe.ResizeTraceLayoutHeight").ToInt64();
        trace.NcDone=GetProp(window,"Ditto.Probe.ResizeTraceNcDone").ToInt64();
        trace.NcTick=GetProp(window,"Ditto.Probe.ResizeTraceNcTick").ToInt64();
        trace.NcWidth=GetProp(window,"Ditto.Probe.ResizeTraceNcWidth").ToInt64();
        trace.NcHeight=GetProp(window,"Ditto.Probe.ResizeTraceNcHeight").ToInt64();
        trace.ClientDone=GetProp(window,"Ditto.Probe.ResizeTraceClientDone").ToInt64();
        trace.ClientTick=GetProp(window,"Ditto.Probe.ResizeTraceClientTick").ToInt64();
        trace.ClientWidth=GetProp(window,"Ditto.Probe.ResizeTraceClientWidth").ToInt64();
        trace.ClientHeight=GetProp(window,"Ditto.Probe.ResizeTraceClientHeight").ToInt64();
        trace.PositionDone=GetProp(window,"Ditto.Probe.ResizeTracePositionDone").ToInt64();
        trace.PositionTick=GetProp(window,"Ditto.Probe.ResizeTracePositionTick").ToInt64();
        trace.PositionWidth=GetProp(window,"Ditto.Probe.ResizeTracePositionWidth").ToInt64();
        trace.PositionHeight=GetProp(window,"Ditto.Probe.ResizeTracePositionHeight").ToInt64();
        trace.SequenceAfter=GetProp(window,"Ditto.Probe.ResizeTraceSequence").ToInt64();
        trace.ReadEndTick=Stopwatch.GetTimestamp();
    }
    public sealed class FastResizeFrame {
        public long StartTick, BlitStartTick, BlitEndTick, EndTick; public bool CaptureTiming; public FastResizeTrace TraceBefore, TraceAfter;
        public long StartMs, GeometryBeforeMs, BlitEndMs, FlushEndMs, CopyEndMs, EndMs, SizeBefore, SizeAfter;
        public Rect Before, After; public bool GeometryRace;
        public byte[] Pixels; public int CheckedPixels, EdgePixels, ExposedPixels, BaselineExpandedPixels;
        public bool BlackPatch, EdgeBlackPatch, ExposedBlackPatch, BaselineExpandedBlackPatch; public Rect BlackBounds;
    }
    public sealed class FastResizeHold {
        public int Cycle, Step, Offset; public long StartMs, EndMs;
        public Point Requested, StartCursor, EndCursor; public Rect StartBounds, EndBounds;
        public bool LeftButtonDownStart, LeftButtonDownEnd;
    }
    public sealed class FastResizeResult {
        public int HitTest, StepPixels, StepDelayMs, Cycles, FrameCapacity, Width, Height, Stride, Radius;
        public int MinimumSamplePeriodMs, HoldEveryCycles, HoldDurationMs, PostReleaseMs;
        public long ClockOriginTick, TraceFrequency;
        public Rect Before, After, WorkArea, CaptureBounds; public Point StartCursor;
        public bool FullWindowDragging, EnteredBeforeMovement, BufferExhausted;
        public long DurationMs, MotionStartMs, MotionEndMs, MotionPixels, LiveResizePaint, ButtonUpMs; public string InputError, CaptureError;
        public FastResizeFrame Baseline; public FastResizeFrame[] Frames; public DragInputStep[] InputSteps; public FastResizeHold[] PeakHolds;
        public Dictionary<string,long> MessageDeltas = new Dictionary<string,long>();
    }
    public static bool SameFastBounds(Rect a, Rect b) {
        return a.Left==b.Left && a.Top==b.Top && a.Right==b.Right && a.Bottom==b.Bottom;
    }
    public static Rect FastCaptureBounds(Rect before, Rect work, int hitTest) {
        if (hitTest!=10 && hitTest!=11 && hitTest!=12 && hitTest!=15) throw new InvalidOperationException("Fast resize requires a single edge");
        Rect bounds=new Rect {Left=before.Left-8,Top=before.Top-8,Right=before.Right+8,Bottom=before.Bottom+8};
        if(hitTest==10) bounds.Left-=96; if(hitTest==11) bounds.Right+=96;
        if(hitTest==12) bounds.Top-=96; if(hitTest==15) bounds.Bottom+=96;
        if(bounds.Left<work.Left || bounds.Top<work.Top || bounds.Right>work.Right || bounds.Bottom>work.Bottom ||
           before.Right-before.Left<300 || before.Bottom-before.Top<270)
            throw new InvalidOperationException("Fast resize capture or trajectory escapes the isolated work area");
        return bounds;
    }
    public static int FastDragOffset(int step, int stepPixels) {
        if(step<1 || (stepPixels!=24 && stepPixels!=48)) throw new InvalidOperationException("Invalid fast resize step");
        int half=96/stepPixels, phase=(step-1)%(2*half)+1;
        return stepPixels*(phase<=half?phase:2*half-phase);
    }
    public static Rect FastPeakBounds(Rect baseline, int hitTest) {
        if(hitTest==10) baseline.Left-=96;else if(hitTest==11) baseline.Right+=96;
        else if(hitTest==12) baseline.Top-=96;else if(hitTest==15) baseline.Bottom+=96;
        else throw new InvalidOperationException("Fast peak observation requires a single edge");
        return baseline;
    }
    static bool InsideFastWindow(int x, int y, Rect rect, int radius) {
        // Stay one native pixel inside the border, and conservatively one more
        // pixel inside the rounded arc. No desktop or synthetic black mask.
        int left=rect.Left+1,top=rect.Top+1,right=rect.Right-1,bottom=rect.Bottom-1;
        if(x<left || x>=right || y<top || y>=bottom) return false;
        if(radius<=0) return true;
        int r=radius+1;
        int cx=x<left+r?left+r:(x>=right-r?right-r-1:x);
        int cy=y<top+r?top+r:(y>=bottom-r?bottom-r-1:y);
        long dx=x-cx,dy=y-cy; return dx*dx+dy*dy<=(long)r*r;
    }
    static bool FastEdgePixel(int x, int y, Rect rect) {
        return x<rect.Left+9 || x>=rect.Right-9 || y<rect.Top+9 || y>=rect.Bottom-9;
    }
    public static void AnalyzeFastFrame(FastResizeFrame frame, Rect capture, int stride, int radius, FastResizeFrame previous, Rect baselineBounds) {
        int width=capture.Right-capture.Left,height=capture.Bottom-capture.Top;
        if(width<=0 || height<=0 || stride<width*3 || frame.Pixels==null || frame.Pixels.Length!=stride*height || radius<0 || radius>96)
            throw new InvalidOperationException("Invalid native fast resize pixel frame");
        frame.CheckedPixels=frame.EdgePixels=frame.ExposedPixels=frame.BaselineExpandedPixels=0;
        frame.BlackPatch=frame.EdgeBlackPatch=frame.ExposedBlackPatch=frame.BaselineExpandedBlackPatch=false; frame.BlackBounds=new Rect();
        int[] heights=new int[width];
        for(int y=0;y<height;y++) {
            int squareRun=0,tallRun=0,wideRun=0;
            for(int x=0;x<width;x++) {
                int sx=capture.Left+x,sy=capture.Top+y,at=y*stride+x*3;
                // The trajectory only expands from baseline. If any WM_SIZE
                // occurred during a sample, including an out-and-back round trip,
                // only the baseline interior is certainly still inside the window.
                bool inside=InsideFastWindow(sx,sy,frame.Before,radius) && InsideFastWindow(sx,sy,frame.After,radius) &&
                    (!frame.GeometryRace || InsideFastWindow(sx,sy,baselineBounds,radius));
                bool edge=inside && (FastEdgePixel(sx,sy,frame.Before)||FastEdgePixel(sx,sy,frame.After));
                bool exposed=inside && previous!=null && !InsideFastWindow(sx,sy,previous.After,radius);
                bool baselineExpanded=inside && !InsideFastWindow(sx,sy,baselineBounds,radius);
                if(inside) frame.CheckedPixels++; if(edge) frame.EdgePixels++; if(exposed) frame.ExposedPixels++;
                if(baselineExpanded) frame.BaselineExpandedPixels++;
                bool black=inside && frame.Pixels[at]<=8 && frame.Pixels[at+1]<=8 && frame.Pixels[at+2]<=8;
                heights[x]=black?heights[x]+1:0;
                squareRun=heights[x]>=8?squareRun+1:0;
                tallRun=heights[x]>=24?tallRun+1:0;
                wideRun=heights[x]>=2?wideRun+1:0;
                int patchWidth=0,patchHeight=0;
                if(squareRun>=8) {patchWidth=8;patchHeight=8;}
                else if(tallRun>=2) {patchWidth=2;patchHeight=24;}
                else if(wideRun>=24) {patchWidth=24;patchHeight=2;}
                if(patchWidth==0) continue;
                Rect patch=new Rect {Left=sx-patchWidth+1,Top=sy-patchHeight+1,Right=sx+1,Bottom=sy+1};
                if(!frame.BlackPatch) frame.BlackBounds=patch; frame.BlackPatch=true;
                if(!frame.EdgeBlackPatch && (FastEdgePixel(patch.Left,patch.Top,frame.Before)||FastEdgePixel(patch.Right-1,patch.Bottom-1,frame.Before)||
                    FastEdgePixel(patch.Left,patch.Top,frame.After)||FastEdgePixel(patch.Right-1,patch.Bottom-1,frame.After))) frame.EdgeBlackPatch=true;
                if(!frame.ExposedBlackPatch && previous!=null &&
                    (!InsideFastWindow(patch.Left,patch.Top,previous.After,radius)||!InsideFastWindow(patch.Right-1,patch.Top,previous.After,radius)||
                     !InsideFastWindow(patch.Left,patch.Bottom-1,previous.After,radius)||!InsideFastWindow(patch.Right-1,patch.Bottom-1,previous.After,radius))) {
                    // A rounded rectangle is convex; a patch entirely inside it
                    // has all four corners inside. No per-patch pixel rescanning.
                    frame.ExposedBlackPatch=true;
                }
                if(!frame.BaselineExpandedBlackPatch &&
                    (!InsideFastWindow(patch.Left,patch.Top,baselineBounds,radius)||!InsideFastWindow(patch.Right-1,patch.Top,baselineBounds,radius)||
                     !InsideFastWindow(patch.Left,patch.Bottom-1,baselineBounds,radius)||!InsideFastWindow(patch.Right-1,patch.Bottom-1,baselineBounds,radius)))
                    frame.BaselineExpandedBlackPatch=true;
            }
        }
    }
    sealed class FastDesktopCapture : IDisposable {
        IntPtr screen,memory,bitmap,previous,bits; readonly Rect bounds; readonly int width,height,length;
        public FastDesktopCapture(Rect area) {
            bounds=area;width=area.Right-area.Left;height=area.Bottom-area.Top;length=((width*3+3)&~3)*height;
            try {
                screen=GetDC(IntPtr.Zero);memory=CreateCompatibleDC(screen);
                var info=new BitmapInfo {Size=40,Width=width,Height=-height,Planes=1,BitCount=24};
                bitmap=CreateDIBSection(screen,ref info,0,out bits,IntPtr.Zero,0);
                if(screen==IntPtr.Zero || memory==IntPtr.Zero || bitmap==IntPtr.Zero || bits==IntPtr.Zero)
                    throw new InvalidOperationException("Cannot allocate reusable fast desktop capture");
                previous=SelectObject(memory,bitmap);
                if(previous==IntPtr.Zero || previous==(IntPtr)(-1)) throw new InvalidOperationException("Cannot select fast desktop bitmap");
            } catch {Dispose();throw;}
        }
        public void Capture(IntPtr window, Stopwatch clock, FastResizeFrame frame) {
            frame.StartMs=clock.ElapsedMilliseconds;
            if(frame.CaptureTiming) frame.StartTick=Stopwatch.GetTimestamp();
            if(frame.TraceBefore!=null) ReadFastResizeTrace(window,frame.TraceBefore);
            frame.SizeBefore=GetProp(window,"Ditto.Probe.WM_SIZE").ToInt64();
            if(!GetWindowRect(window,out frame.Before)) throw new InvalidOperationException("Cannot read fast capture initial geometry");
            frame.GeometryBeforeMs=clock.ElapsedMilliseconds;
            if(frame.CaptureTiming) frame.BlitStartTick=Stopwatch.GetTimestamp();
            if(!BitBlt(memory,0,0,width,height,screen,bounds.Left,bounds.Top,0x00CC0020))
                throw new InvalidOperationException("Cannot capture native desktop pixels during fast resize");
            if(frame.CaptureTiming) frame.BlitEndTick=Stopwatch.GetTimestamp();
            frame.BlitEndMs=clock.ElapsedMilliseconds;
            if(!GdiFlush())
                throw new InvalidOperationException("Cannot capture native desktop pixels during fast resize");
            frame.FlushEndMs=clock.ElapsedMilliseconds;
            Marshal.Copy(bits,frame.Pixels,0,length);
            frame.CopyEndMs=clock.ElapsedMilliseconds;
            if(!GetWindowRect(window,out frame.After)) throw new InvalidOperationException("Cannot read fast capture final geometry");
            frame.SizeAfter=GetProp(window,"Ditto.Probe.WM_SIZE").ToInt64();
            if(frame.TraceAfter!=null) ReadFastResizeTrace(window,frame.TraceAfter);
            if(frame.CaptureTiming) frame.EndTick=Stopwatch.GetTimestamp();
            frame.EndMs=clock.ElapsedMilliseconds;frame.GeometryRace=!SameFastBounds(frame.Before,frame.After)||frame.SizeBefore!=frame.SizeAfter;
        }
        public void Dispose() {
            if(previous!=IntPtr.Zero && previous!=(IntPtr)(-1) && memory!=IntPtr.Zero) SelectObject(memory,previous);
            if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);if(memory!=IntPtr.Zero) DeleteDC(memory);
            if(screen!=IntPtr.Zero) ReleaseDC(IntPtr.Zero,screen);
            previous=bitmap=memory=screen=bits=IntPtr.Zero;
        }
    }
    public static FastResizeResult FastResizeDesktop(IntPtr window, int hitTest, int stepPixels, int stepDelayMs, int radius) {
        return FastResizeDesktop(window,hitTest,stepPixels,stepDelayMs,radius,false);
    }
    public static FastResizeResult FastResizeDesktop(IntPtr window, int hitTest, int stepPixels, int stepDelayMs, int radius, bool observeTrace) {
        return FastResizeDesktop(window,hitTest,stepPixels,stepDelayMs,radius,observeTrace,false);
    }
    // The separate native control records capture timing without Ditto trace reads.
    public static FastResizeResult FastResizeDesktop(IntPtr window, int hitTest, int stepPixels, int stepDelayMs, int radius, bool observeTrace, bool captureTimingOnly) {
        return FastResizeDesktop(window,hitTest,stepPixels,stepDelayMs,radius,observeTrace,captureTimingOnly,false);
    }
    // Only the separate colored-backdrop suite uses the slower 48-step profile.
    public static FastResizeResult FastResizeDesktop(IntPtr window, int hitTest, int stepPixels, int stepDelayMs, int radius, bool observeTrace, bool captureTimingOnly, bool slowProfile) {
        bool captureTiming=observeTrace || captureTimingOnly;
        if(observeTrace && IntPtr.Size!=8) throw new InvalidOperationException("Resize product trace requires the x64 probe");
        if((stepPixels!=24 && stepPixels!=48) || stepDelayMs<1 || (!slowProfile && stepDelayMs>20) || (slowProfile && (stepPixels!=24 || stepDelayMs!=100)) || radius<0 || radius>96)
            throw new InvalidOperationException("Invalid fast resize profile");
        SetForegroundWindow(window);Thread.Sleep(80);
        if(GetForegroundWindow()!=window) throw new InvalidOperationException("Fast resize popup is not foreground");
        var result=new FastResizeResult {HitTest=hitTest,StepPixels=stepPixels,StepDelayMs=stepDelayMs,Radius=radius,
            Cycles=slowProfile?6:(stepPixels==24?24:48),FrameCapacity=512,MinimumSamplePeriodMs=16,HoldEveryCycles=slowProfile?1:(stepPixels==24?4:8),HoldDurationMs=120,PostReleaseMs=240,ButtonUpMs=-1,
            FullWindowDragging=GetFullWindowDragging(),WorkArea=GetDragWorkArea()};
        if(!GetWindowRect(window,out result.Before)) throw new InvalidOperationException("Cannot read fast resize bounds");
        result.CaptureBounds=FastCaptureBounds(result.Before,result.WorkArea,hitTest);
        result.Width=result.CaptureBounds.Right-result.CaptureBounds.Left;result.Height=result.CaptureBounds.Bottom-result.CaptureBounds.Top;
        result.Stride=(result.Width*3+3)&~3;
        Point start=ResizeHitPoint(window,hitTest),saved;
        if(!GetCursorPos(out saved)) throw new InvalidOperationException("Cannot save fast resize cursor");
        var counters=new Dictionary<string,long>();foreach(string message in ProbeMessages) counters[message]=GetProp(window,"Ditto.Probe."+message).ToInt64();
        long liveBefore=GetProp(window,"Ditto.Probe.LiveResizePaint").ToInt64();
        var frames=new FastResizeFrame[result.FrameCapacity];
        for(int i=0;i<frames.Length;i++) frames[i]=new FastResizeFrame {Pixels=new byte[result.Stride*result.Height]};
        result.Baseline=new FastResizeFrame {Pixels=new byte[result.Stride*result.Height]};
        if(captureTiming) {
            result.TraceFrequency=Stopwatch.Frequency;result.Baseline.CaptureTiming=true;
            foreach(FastResizeFrame frame in frames) frame.CaptureTiming=true;
        }
        if(observeTrace) {
            result.Baseline.TraceBefore=new FastResizeTrace();result.Baseline.TraceAfter=new FastResizeTrace();
            foreach(FastResizeFrame frame in frames) {frame.TraceBefore=new FastResizeTrace();frame.TraceAfter=new FastResizeTrace();}
        }
        var inputSteps=new List<DragInputStep>();var peakHolds=new List<FastResizeHold>();
        // Allocation and stable baseline analysis happen before input timing.
        using(var baselineCapture=new FastDesktopCapture(result.CaptureBounds)) {
            var baselineClock=Stopwatch.StartNew();baselineCapture.Capture(window,baselineClock,result.Baseline);
            AnalyzeFastFrame(result.Baseline,result.CaptureBounds,result.Stride,radius,null,result.Before);
        }
        if(result.Baseline.GeometryRace || result.Baseline.BlackPatch || result.Baseline.CheckedPixels<50000) {
            result.InputError="Fast resize stable light-theme baseline is invalid or contains a solid near-black patch";
            result.Frames=new FastResizeFrame[0];result.InputSteps=new DragInputStep[0];result.PeakHolds=new FastResizeHold[0];result.After=result.Before;
            foreach(string message in ProbeMessages) result.MessageDeltas[message]=0;return result;
        }
        Stopwatch clock=new Stopwatch();int running=1,count=0;Exception captureError=null;
        var ready=new ManualResetEvent(false);
        Thread sampler=new Thread(()=> {
            SetThreadDpiAwarenessContext((IntPtr)(-4));
            try {
                using(var capture=new FastDesktopCapture(result.CaptureBounds)) {
                    ready.Set();
                    while(Volatile.Read(ref running)!=0 && count<frames.Length) {
                        capture.Capture(window,clock,frames[count]);
                        long next=frames[count].StartMs+result.MinimumSamplePeriodMs;count++;
                        while(Volatile.Read(ref running)!=0 && clock.ElapsedMilliseconds<next) Thread.Sleep(1);
                    }
                    result.BufferExhausted=Volatile.Read(ref running)!=0 && count==frames.Length;
                }
            } catch(Exception exception) {captureError=exception;ready.Set();}
        });sampler.IsBackground=true;
        bool started=false;
        try {
            if(!result.FullWindowDragging) throw new InvalidOperationException("Fast resize requires full live window dragging");
            if(!SetCursorPos(start.X,start.Y)) throw new InvalidOperationException("Cannot position fast resize cursor");
            Thread.Sleep(30);if(!GetCursorPos(out result.StartCursor) || result.StartCursor.X!=start.X || result.StartCursor.Y!=start.Y)
                throw new InvalidOperationException("Fast resize start cursor was clamped");
            if(captureTiming) result.ClockOriginTick=Stopwatch.GetTimestamp();
            clock.Start();sampler.Start();started=true;
            if(!ready.WaitOne(2000)) throw new InvalidOperationException("Fast desktop sampler did not initialize");
            if(captureError!=null) throw new InvalidOperationException("Fast desktop sampler initialization failed",captureError);
            MouseButton(2);long limit=clock.ElapsedMilliseconds+1000;
            while(clock.ElapsedMilliseconds<limit && GetProp(window,"Ditto.Probe.WM_ENTERSIZEMOVE").ToInt64()==counters["WM_ENTERSIZEMOVE"]) Thread.Sleep(5);
            result.EnteredBeforeMovement=GetProp(window,"Ditto.Probe.WM_ENTERSIZEMOVE").ToInt64()>counters["WM_ENTERSIZEMOVE"];
            if(!result.EnteredBeforeMovement) throw new InvalidOperationException("Fast input did not enter the real resize loop");
            int dx=hitTest==10?-1:hitTest==11?1:0,dy=hitTest==12?-1:hitTest==15?1:0;
            int stepsPerCycle=2*96/stepPixels;
            result.MotionStartMs=clock.ElapsedMilliseconds;Point previousCursor=start;
            for(int step=1;step<=result.Cycles*stepsPerCycle;step++) {
                int offset=FastDragOffset(step,stepPixels),x=start.X+dx*offset,y=start.Y+dy*offset;
                if(x<result.WorkArea.Left || x>=result.WorkArea.Right || y<result.WorkArea.Top || y>=result.WorkArea.Bottom)
                    throw new InvalidOperationException("Fast drag request escaped work area");
                if(!SetCursorPos(x,y)) throw new InvalidOperationException("Cannot move fast resize cursor");
                Thread.Sleep(stepDelayMs);Point actual;Rect bounds;
                if(!GetCursorPos(out actual)||!GetWindowRect(window,out bounds)) throw new InvalidOperationException("Cannot inspect fast resize input");
                inputSteps.Add(new DragInputStep {Cycle=(step-1)/stepsPerCycle+1,Step=step,RequestedX=x,RequestedY=y,ActualX=actual.X,ActualY=actual.Y,
                    WindowWidth=bounds.Right-bounds.Left,WindowHeight=bounds.Bottom-bounds.Top,LeftButtonDown=(GetAsyncKeyState(1)&0x8000)!=0,ElapsedMs=clock.ElapsedMilliseconds});
                result.MotionPixels+=Math.Abs(actual.X-previousCursor.X)+Math.Abs(actual.Y-previousCursor.Y);previousCursor=actual;
                result.MotionEndMs=clock.ElapsedMilliseconds;
                if(actual.X!=x || actual.Y!=y) throw new InvalidOperationException("Fast resize actual cursor differs from request");
                int cycle=(step-1)/stepsPerCycle+1;
                if(offset==96 && cycle%result.HoldEveryCycles==0) {
                    var hold=new FastResizeHold {Cycle=cycle,Step=step,Offset=offset,Requested=new Point {X=x,Y=y},StartMs=clock.ElapsedMilliseconds};
                    peakHolds.Add(hold);
                    if(!GetCursorPos(out hold.StartCursor)||!GetWindowRect(window,out hold.StartBounds))
                        throw new InvalidOperationException("Cannot inspect fast resize peak hold start");
                    hold.LeftButtonDownStart=(GetAsyncKeyState(1)&0x8000)!=0;
                    if(!hold.LeftButtonDownStart || hold.StartCursor.X!=x || hold.StartCursor.Y!=y)
                        throw new InvalidOperationException("Fast resize peak hold start cursor or button mismatch");
                    long holdLimit=hold.StartMs+result.HoldDurationMs;
                    while(clock.ElapsedMilliseconds<holdLimit) Thread.Sleep(1);
                    if(!GetCursorPos(out hold.EndCursor)||!GetWindowRect(window,out hold.EndBounds))
                        throw new InvalidOperationException("Cannot inspect fast resize peak hold end");
                    hold.LeftButtonDownEnd=(GetAsyncKeyState(1)&0x8000)!=0;hold.EndMs=clock.ElapsedMilliseconds;
                    result.MotionEndMs=hold.EndMs;
                    if(!hold.LeftButtonDownEnd || hold.EndCursor.X!=x || hold.EndCursor.Y!=y)
                        throw new InvalidOperationException("Fast resize peak hold end cursor or button mismatch");
                    if(!SameFastBounds(hold.EndBounds,FastPeakBounds(result.Before,hitTest)))
                        throw new InvalidOperationException("Fast resize peak hold ended with unexpected window bounds");
                }
            }
        } catch(Exception exception) {result.InputError=exception.ToString();}
        finally {
            try {MouseButton(4);result.ButtonUpMs=clock.ElapsedMilliseconds;Thread.Sleep(result.PostReleaseMs);}
            catch(Exception exception) {result.InputError=(result.InputError??"")+exception.ToString();}
            finally {
                Volatile.Write(ref running,0);
                if(started && !sampler.Join(3000)) result.CaptureError="Fast desktop sampler did not terminate";
                if(!SetCursorPos(saved.X,saved.Y)) result.InputError=(result.InputError??"")+" Cannot restore cursor";
                if(!started || !sampler.IsAlive) ready.Dispose();
            }
        }
        if(sampler.IsAlive) throw new InvalidOperationException(result.CaptureError);
        if(captureError!=null) result.CaptureError=captureError.ToString();
        result.DurationMs=clock.ElapsedMilliseconds;result.Frames=new FastResizeFrame[count];Array.Copy(frames,result.Frames,count);
        result.InputSteps=inputSteps.ToArray();result.PeakHolds=peakHolds.ToArray();
        if(!GetWindowRect(window,out result.After)) result.InputError=(result.InputError??"")+" Cannot inspect final window";
        foreach(string message in ProbeMessages) result.MessageDeltas[message]=GetProp(window,"Ditto.Probe."+message).ToInt64()-counters[message];
        result.LiveResizePaint=GetProp(window,"Ditto.Probe.LiveResizePaint").ToInt64()-liveBefore;
        FastResizeFrame previous=result.Baseline;
        foreach(var frame in result.Frames) {AnalyzeFastFrame(frame,result.CaptureBounds,result.Stride,radius,previous,result.Before);previous=frame;}
        return result;
    }
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    public static void SetCornerTargetVisible(IntPtr window, bool visible) {
        if(!IsWindow(window)) throw new InvalidOperationException("Invalid corner reference target");
        ShowWindow(window,visible?4:0);
        if(IsWindowVisible(window)!=visible) throw new InvalidOperationException("Cannot change corner reference target visibility");
    }
    public static FastResizeFrame CaptureFastReference(IntPtr window, Rect bounds) {
        if(IsWindowVisible(window)) throw new InvalidOperationException("Corner backdrop reference requires a hidden target");
        int width=bounds.Right-bounds.Left,height=bounds.Bottom-bounds.Top,stride=(width*3+3)&~3;
        if(width<=0 || height<=0) throw new InvalidOperationException("Invalid corner reference bounds");
        var frame=new FastResizeFrame {Pixels=new byte[checked(stride*height)]};
        using(var capture=new FastDesktopCapture(bounds)) capture.Capture(window,Stopwatch.StartNew(),frame);
        if(IsWindowVisible(window)) throw new InvalidOperationException("Corner target became visible during reference capture");
        return frame;
    }
    public static void SaveFastFrameArchive(FastResizeResult drag, string path) {
        using(var file=System.IO.File.Create(path))
        using(var gzip=new System.IO.Compression.GZipStream(file,System.IO.Compression.CompressionLevel.Fastest))
        using(var writer=new System.IO.BinaryWriter(gzip)) {
            writer.Write(System.Text.Encoding.ASCII.GetBytes("DQPFAST1"));
            writer.Write(drag.Width);writer.Write(drag.Height);writer.Write(drag.Stride);writer.Write(drag.Frames.Length+1);
            writer.Write(drag.Baseline.Pixels);foreach(var frame in drag.Frames) writer.Write(frame.Pixels);
        }
    }


    public sealed class DesktopFrame {
        public long ElapsedMs; public int WindowWidth, WindowHeight, Edges;
        public int WindowEdges, NonClientEdges, BottomEdges; public byte[] WindowPixels;
        public int WindowStride; public byte[] WindowNativePixels; public Rect WindowBounds;
        public int Width = 192, Height = 144; public byte[] Pixels;
    }
    public sealed class DragInputStep {
        public int Cycle, Step, RequestedX, RequestedY, ActualX, ActualY, WindowWidth, WindowHeight;
        public bool LeftButtonDown; public long ElapsedMs;
    }
    public sealed class DragResult {
        public int HitTest, MaxWidthChange, MaxHeightChange; public long DurationMs;
        public int Cycles = 3, StepsPerCycle = 48, StepDelayMs = 20;
        public bool FullWindowDragging, EnteredBeforeMovement;
        public string InputError, CaptureError;
        public Point StartCursor;
        public Rect Before, After, DragWorkArea; public DesktopFrame Baseline; public DesktopFrame[] Frames;
        public DragInputStep[] InputSteps;
        public Dictionary<string, long> MessageDeltas = new Dictionary<string, long>();
    }
    static readonly string[] ProbeMessages = { "WM_SIZE", "WM_PAINT", "WM_ERASEBKGND", "WM_NCPAINT", "WM_ENTERSIZEMOVE", "WM_EXITSIZEMOVE" };
    public static bool GetFullWindowDragging() {
        int enabled;
        if (!ReadSystemParameter(0x26, 0, out enabled, 0))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "Cannot read SPI_GETDRAGFULLWINDOWS");
        return enabled != 0;
    }
    public static void SetFullWindowDragging(bool enabled) {
        // No SPIF_UPDATEINIFILE or SPIF_SENDCHANGE: only the disposable runner's
        // session changes, and the script restores its original value in finally.
        if (!WriteSystemParameter(0x25, enabled ? 1u : 0u, IntPtr.Zero, 0))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "Cannot set SPI_SETDRAGFULLWINDOWS");
    }
    public static Rect GetDragWorkArea() {
        Rect area;
        if (!ReadWorkArea(0x30, 0, out area, 0))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "Cannot read SPI_GETWORKAREA");
        return area;
    }
    public static Rect FitDragBounds(Rect area) {
        // Keep the entire 96px trajectory on all four sides inside the work
        // area, with an 8px guard; SetCursorPos otherwise silently clamps it.
        int width = Math.Min(420, area.Right - area.Left - 208);
        int height = Math.Min(540, area.Bottom - area.Top - 208);
        if (width < 300 || height < 270)
            throw new InvalidOperationException("The isolated desktop work area is too small for a complete four-sided drag trajectory");
        int left = area.Left + (area.Right - area.Left - width) / 2;
        int top = area.Top + (area.Bottom - area.Top - height) / 2;
        return new Rect { Left = left, Top = top, Right = left + width, Bottom = top + height };
    }
    public static int DragOffset(int step) {
        int phase = (step - 1) % 48 + 1;
        return 4 * (phase <= 24 ? phase : 48 - phase);
    }
    static void MouseButton(uint flags) {
        Input[] input = { new Input { Mouse = new MouseInput { Flags = flags } } };
        if (SendInput(1, input, Marshal.SizeOf(typeof(Input))) != 1) throw new InvalidOperationException("SendInput failed on the isolated runner desktop");
    }
    static DesktopFrame CaptureListDesktop(IntPtr window, IntPtr list, Stopwatch clock) {
        Rect bounds, outer;
        if (!GetWindowRect(list, out bounds) || !GetWindowRect(window, out outer)) throw new InvalidOperationException("Cannot read the isolated test window bounds");
        // This is a desktop capture, not WM_PRINT. Capture only the test list.
        // An 8px inset exceeds the 4px maximum mouse step and excludes its frame.
        int sourceWidth = Math.Min(320, bounds.Right - bounds.Left - 16);
        int sourceHeight = Math.Min(240, bounds.Bottom - bounds.Top - 16);
        if (sourceWidth < 80 || sourceHeight < 80) throw new InvalidOperationException("Test list too small for desktop sampling");
        DesktopFrame frame = new DesktopFrame { ElapsedMs = clock.ElapsedMilliseconds, WindowWidth = outer.Right - outer.Left, WindowHeight = outer.Bottom - outer.Top };
        BitmapInfo info = new BitmapInfo { Size = 40, Width = frame.Width, Height = -frame.Height, Planes = 1, BitCount = 24 };
        IntPtr screen = GetDC(IntPtr.Zero), memory = IntPtr.Zero, bitmap = IntPtr.Zero, previous = IntPtr.Zero, bits;
        try {
            memory = CreateCompatibleDC(screen);
            bitmap = CreateDIBSection(screen, ref info, 0, out bits, IntPtr.Zero, 0);
            if (screen == IntPtr.Zero || memory == IntPtr.Zero || bitmap == IntPtr.Zero) throw new InvalidOperationException("Cannot allocate desktop sample");
            previous = SelectObject(memory, bitmap);
            if (!StretchBlt(memory, 0, 0, frame.Width, frame.Height, screen, bounds.Left + 8, bounds.Top + 8, sourceWidth, sourceHeight, 0x00CC0020))
                throw new InvalidOperationException("Desktop capture failed");
            GdiFlush();
            frame.Pixels = new byte[frame.Width * frame.Height * 3]; // 192px rows have no padding.
            Marshal.Copy(bits, frame.Pixels, 0, frame.Pixels.Length);
            frame.Edges = CountDesktopEdges(frame.Pixels, frame.Width, frame.Height);
            CaptureWindowDesktop(window, list, frame);
            return frame;
        } finally {
            if (previous != IntPtr.Zero) SelectObject(memory, previous);
            if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
            if (memory != IntPtr.Zero) DeleteDC(memory);
            if (screen != IntPtr.Zero) ReleaseDC(IntPtr.Zero, screen);
        }
    }
    static void CaptureWindowDesktop(IntPtr window, IntPtr list, DesktopFrame frame, bool keepNative = false) {
        Rect bounds, client, listBounds; Point origin = new Point();
        if (!GetWindowRect(window, out bounds) || !GetWindowRect(list, out listBounds) ||
            !GetClientRect(window, out client) || !ClientToScreen(window, ref origin))
            throw new InvalidOperationException("Cannot locate whole-window desktop sample regions");
        frame.WindowBounds = bounds;
        int width = bounds.Right - bounds.Left, height = bounds.Bottom - bounds.Top, stride = (width * 3 + 3) & ~3;
        BitmapInfo nativeInfo = new BitmapInfo { Size = 40, Width = width, Height = -height, Planes = 1, BitCount = 24 };
        BitmapInfo previewInfo = new BitmapInfo { Size = 40, Width = 192, Height = -256, Planes = 1, BitCount = 24 };
        IntPtr screen = GetDC(IntPtr.Zero), nativeDC = IntPtr.Zero, previewDC = IntPtr.Zero;
        IntPtr nativeBitmap = IntPtr.Zero, previewBitmap = IntPtr.Zero, nativePrevious = IntPtr.Zero, previewPrevious = IntPtr.Zero;
        IntPtr region = CreateRectRgn(0, 0, 0, 0), nativeBits, previewBits;
        try {
            nativeDC = CreateCompatibleDC(screen); previewDC = CreateCompatibleDC(screen);
            nativeBitmap = CreateDIBSection(screen, ref nativeInfo, 0, out nativeBits, IntPtr.Zero, 0);
            previewBitmap = CreateDIBSection(screen, ref previewInfo, 0, out previewBits, IntPtr.Zero, 0);
            if (screen == IntPtr.Zero || nativeDC == IntPtr.Zero || previewDC == IntPtr.Zero || nativeBitmap == IntPtr.Zero || previewBitmap == IntPtr.Zero)
                throw new InvalidOperationException("Cannot allocate whole-window desktop sample");
            nativePrevious = SelectObject(nativeDC, nativeBitmap); previewPrevious = SelectObject(previewDC, previewBitmap);
            byte[] nativePixels = new byte[stride * height];
            Marshal.Copy(nativePixels, 0, nativeBits, nativePixels.Length);
            // The window region excludes transparent rounded corners. Its outside
            // stays initialized black, so no desktop pixels there enter the artifact.
            if (GetWindowRgn(window, region) > 0) SelectClipRgn(nativeDC, region);
            if (!StretchBlt(nativeDC, 0, 0, width, height, screen, bounds.Left, bounds.Top, width, height, 0x00CC0020))
                throw new InvalidOperationException("Whole-window desktop capture failed");
            SelectClipRgn(nativeDC, IntPtr.Zero);
            GdiFlush();
            Marshal.Copy(nativeBits, nativePixels, 0, nativePixels.Length);
            if (keepNative) { frame.WindowNativePixels = nativePixels; frame.WindowStride = stride; frame.WindowWidth = width; frame.WindowHeight = height; }
            int clientLeft = origin.X - bounds.Left, clientTop = origin.Y - bounds.Top;
            int clientRight = clientLeft + client.Right, clientBottom = clientTop + client.Bottom;
            int listBottom = listBounds.Bottom - bounds.Top;
            for (int y = 1; y < height - 1; ++y) for (int x = 1; x < width - 1; ++x) {
                int index = y * stride + x * 3;
                if (Math.Abs(nativePixels[index] - nativePixels[index - 3]) + Math.Abs(nativePixels[index + 1] - nativePixels[index - 2]) + Math.Abs(nativePixels[index + 2] - nativePixels[index - 1]) <= 64) continue;
                if (x < clientLeft || x >= clientRight || y < clientTop || y >= clientBottom) ++frame.NonClientEdges;
                else if (y >= listBottom) ++frame.BottomEdges;
            }
            if (!StretchBlt(previewDC, 0, 0, 192, 256, nativeDC, 0, 0, width, height, 0x00CC0020))
                throw new InvalidOperationException("Whole-window desktop preview failed");
            GdiFlush();
            frame.WindowPixels = new byte[192 * 256 * 3];
            Marshal.Copy(previewBits, frame.WindowPixels, 0, frame.WindowPixels.Length);
            frame.WindowEdges = CountDesktopEdges(frame.WindowPixels, 192, 256);
        } finally {
            if (nativePrevious != IntPtr.Zero) SelectObject(nativeDC, nativePrevious);
            if (previewPrevious != IntPtr.Zero) SelectObject(previewDC, previewPrevious);
            if (nativeBitmap != IntPtr.Zero) DeleteObject(nativeBitmap);
            if (previewBitmap != IntPtr.Zero) DeleteObject(previewBitmap);
            if (nativeDC != IntPtr.Zero) DeleteDC(nativeDC);
            if (previewDC != IntPtr.Zero) DeleteDC(previewDC);
            if (screen != IntPtr.Zero) ReleaseDC(IntPtr.Zero, screen);
            DeleteObject(region);
        }
    }
    public static DesktopFrame CaptureWindowColors(IntPtr window, IntPtr list) {
        DesktopFrame frame = new DesktopFrame();
        CaptureWindowDesktop(window, list, frame, true);
        return frame;
    }
    public static int CountExactColor(byte[] pixels, int stride, int width, int height, int color) {
        int count = 0, r = color & 255, g = (color >> 8) & 255, b = (color >> 16) & 255;
        for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
            int i = y * stride + x * 3;
            if (pixels[i] == b && pixels[i + 1] == g && pixels[i + 2] == r) ++count;
        }
        return count;
    }
    public static int CountExactColorRect(byte[] pixels, int stride, int width, int height, Rect area, int color) {
        if (area.Left < 0 || area.Top < 0 || area.Right > width || area.Bottom > height ||
            area.Right <= area.Left || area.Bottom <= area.Top || stride < width * 3 || pixels.Length < stride * height)
            throw new InvalidOperationException("Invalid exact-color sample rectangle");
        int count=0, r=color&255, g=(color>>8)&255, b=(color>>16)&255;
        for (int y=area.Top; y<area.Bottom; y++) for (int x=area.Left; x<area.Right; x++) {
            int i=y*stride+x*3;
            if (pixels[i]==b && pixels[i+1]==g && pixels[i+2]==r) count++;
        }
        return count;
    }
    public static int CountDesktopEdges(byte[] pixels, int width, int height) {
        int edges = 0;
        for (int y = 0; y < height; ++y) for (int x = 1; x < width; ++x) {
            int index = (y * width + x) * 3;
            if (Math.Abs(pixels[index] - pixels[index - 3]) + Math.Abs(pixels[index + 1] - pixels[index - 2]) + Math.Abs(pixels[index + 2] - pixels[index - 1]) > 64) ++edges;
        }
        return edges;
    }
    static Point ResizeHitPoint(IntPtr window, int hitTest) {
        Rect rect; GetWindowRect(window, out rect);
        IntPtr region = CreateRectRgn(0, 0, 0, 0);
        bool hasRegion = GetWindowRgn(window, region) > 0;
        try {
            int width = rect.Right - rect.Left, height = rect.Bottom - rect.Top;
            int reach = Math.Max(12, GetDpiForWindow(window) / 6);
            for (int a = 1; a <= reach; ++a) for (int b = 1; b <= reach; ++b) {
                int x = width / 2, y = height / 2;
                if (hitTest == 10 || hitTest == 13 || hitTest == 16) x = a;
                if (hitTest == 11 || hitTest == 14 || hitTest == 17) x = width - a;
                if (hitTest == 12 || hitTest == 13 || hitTest == 14) y = b;
                if (hitTest == 15 || hitTest == 16 || hitTest == 17) y = height - b;
                if (hasRegion && !PtInRegion(region, x, y)) continue;
                Point point = new Point { X = rect.Left + x, Y = rect.Top + y };
                IntPtr packed = (IntPtr)((point.Y << 16) | (point.X & 0xffff));
                if (SendMessage(window, 0x84, IntPtr.Zero, packed).ToInt32() == hitTest) return point;
            }
            throw new InvalidOperationException("No visible resize hit target for HT=" + hitTest);
        } finally { DeleteObject(region); }
    }
    public static DragResult DragResizeDesktop(IntPtr window, IntPtr list, int hitTest) {
        SetForegroundWindow(window); Thread.Sleep(80);
        if (GetForegroundWindow() != window) throw new InvalidOperationException("The isolated test popup is not foreground; desktop samples would be invalid");
        DragResult result = new DragResult { HitTest = hitTest, FullWindowDragging = GetFullWindowDragging(), DragWorkArea = GetDragWorkArea() };
        if (!GetWindowRect(window, out result.Before)) throw new InvalidOperationException("Cannot inspect the initial desktop drag bounds");
        if (result.Before.Left - result.DragWorkArea.Left < 104 || result.Before.Top - result.DragWorkArea.Top < 104 ||
            result.DragWorkArea.Right - result.Before.Right < 104 || result.DragWorkArea.Bottom - result.Before.Bottom < 104)
            throw new InvalidOperationException("The desktop drag window lacks the required 104px work-area margin");
        Point start = ResizeHitPoint(window, hitTest), saved; GetCursorPos(out saved);
        Dictionary<string, long> before = new Dictionary<string, long>();
        foreach (string message in ProbeMessages) before[message] = GetProp(window, "Ditto.Probe." + message).ToInt64();
        Stopwatch clock = Stopwatch.StartNew();
        result.Baseline = CaptureListDesktop(window, list, clock);
        if (result.Baseline.Edges < 40) throw new InvalidOperationException("Desktop baseline has no synthetic text; runner desktop may be unavailable");
        List<DesktopFrame> frames = new List<DesktopFrame>();
        Exception captureError = null;
        int running = 1;
        Thread sampler = new Thread(() => {
            SetThreadDpiAwarenessContext((IntPtr)(-4));
            try {
                while (Volatile.Read(ref running) != 0 && frames.Count < 240) {
                    frames.Add(CaptureListDesktop(window, list, clock)); Thread.Sleep(8);
                }
            } catch (Exception exception) { captureError = exception; }
        });
        sampler.IsBackground = true;
        if (!SetCursorPos(start.X, start.Y)) throw new InvalidOperationException("Cannot position the isolated runner mouse");
        Thread.Sleep(30); GetCursorPos(out result.StartCursor);
        List<DragInputStep> inputSteps = new List<DragInputStep>();
        sampler.Start();
        try {
            if (!result.FullWindowDragging) throw new InvalidOperationException("Live window dragging is disabled; an outline-only loop cannot validate rendering");
            MouseButton(2); // MOUSEEVENTF_LEFTDOWN enters the real modal size loop.
            long enterLimit = clock.ElapsedMilliseconds + 1000;
            while (clock.ElapsedMilliseconds < enterLimit &&
                   GetProp(window, "Ditto.Probe.WM_ENTERSIZEMOVE").ToInt64() == before["WM_ENTERSIZEMOVE"]) Thread.Sleep(5);
            result.EnteredBeforeMovement = GetProp(window, "Ditto.Probe.WM_ENTERSIZEMOVE").ToInt64() > before["WM_ENTERSIZEMOVE"];
            if (!result.EnteredBeforeMovement) throw new InvalidOperationException("Real mouse input did not enter the modal size loop before movement");
            int dx = hitTest == 10 || hitTest == 13 || hitTest == 16 ? -1 : hitTest == 11 || hitTest == 14 || hitTest == 17 ? 1 : 0;
            int dy = hitTest == 12 || hitTest == 13 || hitTest == 14 ? -1 : hitTest == 15 || hitTest == 16 || hitTest == 17 ? 1 : 0;
            // Repeat at the original 4px/20ms speed. Extending the input rather
            // than slowing it gives the hosted desktop time for >=20 samples.
            for (int step = 1; step <= result.Cycles * result.StepsPerCycle; ++step) {
                int offset = DragOffset(step), x = start.X + dx * offset, y = start.Y + dy * offset;
                if (x < result.DragWorkArea.Left || x >= result.DragWorkArea.Right ||
                    y < result.DragWorkArea.Top || y >= result.DragWorkArea.Bottom)
                    throw new InvalidOperationException("Requested drag cursor is outside the actual desktop work area");
                if (!SetCursorPos(x, y)) throw new InvalidOperationException("Cannot move the isolated runner mouse");
                Thread.Sleep(result.StepDelayMs);
                Point actual; Rect bounds;
                if (!GetCursorPos(out actual) || !GetWindowRect(window, out bounds)) throw new InvalidOperationException("Cannot inspect the real drag input");
                inputSteps.Add(new DragInputStep { Cycle = (step - 1) / result.StepsPerCycle + 1, Step = step,
                    RequestedX = x, RequestedY = y, ActualX = actual.X, ActualY = actual.Y,
                    LeftButtonDown = (GetAsyncKeyState(1) & 0x8000) != 0, ElapsedMs = clock.ElapsedMilliseconds,
                    WindowWidth = bounds.Right - bounds.Left, WindowHeight = bounds.Bottom - bounds.Top });
                if (actual.X != x || actual.Y != y)
                    throw new InvalidOperationException("Actual drag cursor was clamped or moved: requested " + x + "," + y + "; actual " + actual.X + "," + actual.Y);
            }
        } catch (Exception exception) {
            result.InputError = exception.ToString();
        } finally {
            try { MouseButton(4); Thread.Sleep(40); }
            catch (Exception exception) { result.InputError = (result.InputError ?? "") + exception.ToString(); }
            finally { Volatile.Write(ref running, 0); sampler.Join(3000); SetCursorPos(saved.X, saved.Y); }
        }
        if (sampler.IsAlive) throw new InvalidOperationException("Desktop sampler did not terminate");
        if (captureError != null) result.CaptureError = captureError.ToString();
        result.DurationMs = clock.ElapsedMilliseconds; result.Frames = frames.ToArray(); result.InputSteps = inputSteps.ToArray();
        GetWindowRect(window, out result.After);
        foreach (DesktopFrame frame in result.Frames) {
            result.MaxWidthChange = Math.Max(result.MaxWidthChange, Math.Abs(frame.WindowWidth - (result.Before.Right - result.Before.Left)));
            result.MaxHeightChange = Math.Max(result.MaxHeightChange, Math.Abs(frame.WindowHeight - (result.Before.Bottom - result.Before.Top)));
        }
        foreach (string message in ProbeMessages) result.MessageDeltas[message] = GetProp(window, "Ditto.Probe." + message).ToInt64() - before[message];
        return result;
    }
}
'@

$script:probeResults = [Collections.Generic.List[object]]::new()
$script:uiColorRgb = [ordered]@{
    ClipPasted=@(170,80,130); SearchMatch=@(180,220,80); SearchFocusBorder=@(210,100,60);
    SelectedBG=@(36,64,96); SelectedText=@(255,220,160); InactiveSelectedBG=@(80,68,96);
    InactiveSelectedText=@(210,235,255); IndexDivider=@(90,110,180); ScrollThumb=@(120,100,170);
    ScrollThumbHover=@(170,130,210); ScrollTrack=@(228,224,236); StarIcon=@(230,130,80);
    StickyIcon=@(120,190,140); ShortcutIcon=@(80,160,200); GroupIcon=@(180,150,80); InGroupIcon=@(170,110,160)
}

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

function Save-PreviewCheckpoint([string]$Stage) {
    $script:previewStage = $Stage
    $allPassed = $script:previewChecks.Count -eq 7 -and @($script:previewChecks | Where-Object { !$_.passed }).Count -eq 0
    [ordered]@{schemaVersion=1; environment='Disposable GitHub-hosted Windows only'; lastStage=$Stage;
        completed=($Stage -eq 'completed' -and $allPassed -and $script:previewFailures.Count -eq 0);
        failures=@($script:previewFailures.ToArray()); failureDetails=@($script:previewFailureDetails.ToArray()); checks=@($script:previewChecks.ToArray())} |
        ConvertTo-Json -Depth 14 | Set-Content -LiteralPath 'checks/preview-checks.json' -Encoding utf8
}

function Get-PreviewFailureDetail([Management.Automation.ErrorRecord]$Failure) {
    $detail=[ordered]@{message=$Failure.Exception.Message;exception=$Failure.Exception.ToString();
        scriptStackTrace=$Failure.ScriptStackTrace;positionMessage=$Failure.InvocationInfo.PositionMessage;
        fullyQualifiedErrorId=$Failure.FullyQualifiedErrorId}
    for ($cause=$Failure.Exception; $null -ne $cause; $cause=$cause.InnerException) {
        foreach ($key in 'cursorRequested','cursorMove','cursorSamples','cursorWaitMs','previewPaint','previewFailures') {
            if ($cause.Data.Contains($key) -and -not $detail.Contains($key)) { $detail[$key]=$cause.Data[$key] }
        }
    }
    return $detail
}

function Save-PreviewSample($Sample, [string]$Name) {
    $image = [Drawing.Bitmap]::new($Sample.WindowWidth, $Sample.WindowHeight, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, $image.Width, $image.Height), [Drawing.Imaging.ImageLockMode]::WriteOnly, $image.PixelFormat)
        try { [Runtime.InteropServices.Marshal]::Copy($Sample.WindowNativePixels, 0, $locked.Scan0, $Sample.WindowNativePixels.Length) }
        finally { $image.UnlockBits($locked) }
        $image.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $image.Dispose() }
}

function Save-PreviewJointDesktop([IntPtr[]]$Windows, [int]$ProcessId, [string]$Name) {
    # Include the actual visible parent pixels behind the modal dialog. WM_PRINT
    # of the advanced dialog alone cannot reveal a layered dimmer or its frame.
    if ($Windows.Count -eq 0) { throw 'Expected at least one isolated modal window to capture' }
    $rectangles = @(foreach ($window in $Windows) {
        [QuickPasteProbe]::RequireWindow($window, $ProcessId, 'capture isolated modal pair')
        Get-ProbeRect $window
    })
    [int]$left = ($rectangles.Left | Measure-Object -Minimum).Minimum
    [int]$top = ($rectangles.Top | Measure-Object -Minimum).Minimum
    [int]$right = ($rectangles.Right | Measure-Object -Maximum).Maximum
    [int]$bottom = ($rectangles.Bottom | Measure-Object -Maximum).Maximum
    $work = [QuickPasteProbe]::GetDragWorkArea()
    if ($left -lt $work.Left -or $top -lt $work.Top -or $right -gt $work.Right -or $bottom -gt $work.Bottom) { throw 'Isolated modal screenshot extends outside the real work area' }
    $image = [Drawing.Bitmap]::new([int]($right-$left), [int]($bottom-$top), [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $graphics.Clear([Drawing.Color]::Black)
        foreach ($rect in $rectangles) {
            # Copy only the test windows' union, leaving unrelated desktop areas black.
            $graphics.CopyFromScreen($rect.Left, $rect.Top, [int]($rect.Left-$left), [int]($rect.Top-$top), [Drawing.Size]::new($rect.Right-$rect.Left, $rect.Bottom-$rect.Top))
        }
        $image.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $graphics.Dispose(); $image.Dispose() }
    return [ordered]@{file="$Name.png"; bounds=@{left=$left;top=$top;right=$right;bottom=$bottom}; windows=@($Windows | ForEach-Object { $_.ToInt64() })}
}

function Get-PreviewWindows([int]$ProcessId) {
    return @([QuickPasteProbe]::ProcessWindows($ProcessId) | Where-Object { [QuickPasteProbe]::WindowClass($_) -eq 'tooltips_class32' })
}

function Wait-HoverPreview([int]$ProcessId, [string]$Prefix, [int]$DatabaseId) {
    $limit = [DateTime]::UtcNow.AddSeconds(5)
    do {
        $tips = @(Get-PreviewWindows $ProcessId)
        if ($tips.Count -gt 1) { throw 'Multiple native hover previews became visible in the isolated process' }
        if ($tips.Count -eq 1) {
            $text = [QuickPasteProbe]::ReadTextBounded($tips[0], 'read actual hover preview text')
            if ($text.StartsWith($Prefix, [StringComparison]::Ordinal) -and $text -match "(?m)^Database ID: $DatabaseId`r?$") {
                return [ordered]@{window=$tips[0]; text=$text}
            }
        }
        if ([DateTime]::UtcNow -gt $limit) { throw "Hover preview did not show fixture ${DatabaseId}: $text" }
        Start-Sleep -Milliseconds 60
    } while ($true)
}

function Wait-PreviewPixels([IntPtr]$Tip, [int]$ProcessId, [int]$Radius, [int]$Dpi, [hashtable]$Spec, $BodyRoi = $null) {
    # Native tips can be visible before their fade-in has painted the text/frame.
    # Keep the pixel thresholds and require two identical complete desktop samples.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $previousHash = $null
    $evidence = [ordered]@{attempts=0;waitMs=0;stableCaptures=0;firstPixels=$null;lastPixels=$null;firstSha256=$null;finalSha256=$null;passed=$false}
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        do {
            [QuickPasteProbe]::RequireWindow($Tip,$ProcessId,'wait for visible preview painting')
            $sample = [QuickPasteProbe]::CaptureWindowColors($Tip,$Tip)
            if ($null -eq $BodyRoi) {
                $pixels = [QuickPasteProbe]::MeasurePreviewPixels($sample,$Radius,[math]::Max(1,[int][math]::Floor($Dpi/96+0.5)),$Spec.background,$Spec.foreground,$Spec.border)
                $valid = $pixels.BackgroundPixels -ge [math]::Max(50,[int]($pixels.RegionPixels/4)) -and $pixels.TextPixels -ge 8 -and $pixels.BorderPixels -ge 20 -and $pixels.BorderMismatches -eq 0
            } else {
                $area = ($BodyRoi.Right-$BodyRoi.Left)*($BodyRoi.Bottom-$BodyRoi.Top)
                $pixels = [ordered]@{BackgroundPixels=([QuickPasteProbe]::CountExactColorRect($sample.WindowNativePixels,$sample.WindowStride,$sample.WindowWidth,$sample.WindowHeight,$BodyRoi,$Spec.background));
                    TextPixels=([QuickPasteProbe]::CountExactColorRect($sample.WindowNativePixels,$sample.WindowStride,$sample.WindowWidth,$sample.WindowHeight,$BodyRoi,$Spec.foreground));BorderPixels=0;BorderMismatches=0;RegionPixels=$area}
                $valid = $area -ge 1000 -and $pixels.BackgroundPixels -ge [int]($area/2) -and $pixels.TextPixels -ge 8
            }
            $hash = [BitConverter]::ToString($sha.ComputeHash($sample.WindowNativePixels)).Replace('-','').ToLowerInvariant()
            $evidence.attempts++
            $evidence.lastPixels=[ordered]@{BackgroundPixels=$pixels.BackgroundPixels;TextPixels=$pixels.TextPixels;BorderPixels=$pixels.BorderPixels;BorderMismatches=$pixels.BorderMismatches;RegionPixels=$pixels.RegionPixels}
            if ($evidence.attempts -eq 1) { $evidence.firstPixels=$evidence.lastPixels;$evidence.firstSha256=$hash }
            if ($valid) {
                $evidence.stableCaptures = if ($previousHash -ceq $hash) { $evidence.stableCaptures+1 } else { 1 }
                $previousHash=$hash
            } else { $evidence.stableCaptures=0;$previousHash=$null }
            $evidence.waitMs=$watch.ElapsedMilliseconds
            $evidence.finalSha256=$hash
            if ($evidence.stableCaptures -ge 2) { $evidence.passed=$true;return @{sample=$sample;pixels=$pixels;evidence=$evidence} }
            if ($watch.ElapsedMilliseconds -ge 4000) {
                $failure=[InvalidOperationException]::new("Preview did not finish painting with stable configured pixels: $($evidence | ConvertTo-Json -Depth 6 -Compress)")
                $failure.Data['previewPaint']=$evidence
                throw $failure
            }
            Start-Sleep -Milliseconds 60
        } while ($true)
    } finally { $sha.Dispose();$watch.Stop() }
}

function Test-HoverPreview([IntPtr]$Popup, [IntPtr]$List, [int]$ProcessId, [string]$Name, [hashtable]$Spec) {
    Save-PreviewCheckpoint "$Name-started"
    $result = [ordered]@{kind='hover'; name=$Name; passed=$false; processId=$ProcessId; configuration=$Spec; rows=@(); error=$null}
    $savedCursor = [QuickPasteProbe]::ReadCursor()
    $result.savedCursor=$savedCursor
    try {
        [QuickPasteProbe]::ActivateChecked($Popup, $ProcessId)
        $work = [QuickPasteProbe]::GetDragWorkArea()
        if (-not [QuickPasteProbe]::MoveWindow($Popup, $work.Left+60, $work.Top+60, 500, 440, $true)) { throw 'Cannot place the isolated preview popup' }
        $origin=[QuickPasteProbe+Point]::new()
        if(-not [QuickPasteProbe]::ClientToScreen($List,[ref]$origin)){throw 'Cannot locate isolated preview list origin'}
        $result.popup=$Popup.ToInt64();$result.list=$List.ToInt64();$result.listBounds=Get-ProbeRect $List;$result.listClientOrigin=$origin
        $listFont = [QuickPasteProbe]::ReadFont($List)
        $expectedFontHeight = -[int][math]::Floor(20*[QuickPasteProbe]::GetDpiForWindow($List)/96+0.5)
        if ($listFont.FaceName -cne 'Consolas' -or $listFont.Height -ne $expectedFontHeight -or $listFont.Weight -ne 500) { throw 'Preview fixture did not load its nondefault list font' }
        $result.listFont = $listFont
        $fontFields = @('Height','Width','Escapement','Orientation','Weight','Italic','Underline','StrikeOut','CharSet','OutPrecision','ClipPrecision','Quality','PitchAndFamily','FaceName')
        $fixtures = @(@{index=0;id=1;prefix="Preview Alpha 第一条`r`nAlpha body 唯一内容 A`r`n"},
                      @{index=1;id=2;prefix="Preview Beta 第二条`r`nBeta body 唯一内容 B`r`n"})
        foreach ($fixture in $fixtures) {
            $result.activeFixture=$fixture.id
            Save-PreviewCheckpoint "$Name-hover-$($fixture.id)"
            $fixtureRowRect=[QuickPasteProbe]::ListItemRect($List,$fixture.index,$ProcessId)
            $pointer = [QuickPasteProbe]::HoverListItem($List, $fixture.index, $ProcessId)
            $shown = Wait-HoverPreview $ProcessId $fixture.prefix $fixture.id
            $tip = [IntPtr]$shown.window
            $owner = [QuickPasteProbe]::GetWindow($tip, 4)
            if ($owner -ne $List -and $owner -ne $Popup -and -not [QuickPasteProbe]::IsChild($Popup, $owner)) { throw 'Hover preview belongs to another window chain' }
            $passiveHitTest=[QuickPasteProbe]::SendMessageBounded($tip,0x84,0,0,'check passive preview hit testing').ToInt64()
            if ($passiveHitTest -ne -1) { throw 'Passive hover preview intercepts mouse input' }
            $font = [QuickPasteProbe]::ReadFont($tip)
            foreach ($field in $fontFields) { if ($font.$field -cne $listFont.$field) { throw "Hover font differs from list in $field" } }
            $dpi = [QuickPasteProbe]::GetDpiForWindow($tip)
            $rect = Get-ProbeRect $tip
            [int]$width = $rect.Right-$rect.Left
            [int]$height = $rect.Bottom-$rect.Top
            $radius = [math]::Min([int][math]::Floor($Spec.resolvedRadius*$dpi/96+0.5), [int][math]::Floor([math]::Min($width,$height)/2))
            $actual = [QuickPasteProbe]::CreateRectRgn(0,0,0,0)
            $expected = [QuickPasteProbe]::CreateRoundRectRgn(0,0,$width+1,$height+1,2*$radius,2*$radius)
            try {
                $regionType = [QuickPasteProbe]::GetWindowRgn($tip,$actual)
                $regionMatches = if ($radius -eq 0) { $regionType -eq 0 } else { $regionType -eq 3 -and [QuickPasteProbe]::EqualRgn($actual,$expected) }
                if (!$regionMatches) { throw "Hover preview radius does not match $($Spec.resolvedRadius) logical pixels" }
            } finally { [void][QuickPasteProbe]::DeleteObject($actual); [void][QuickPasteProbe]::DeleteObject($expected) }
            $background = [QuickPasteProbe]::SendMessageBounded($tip,0x416,0,0,'read native preview background').ToInt32()
            $foreground = [QuickPasteProbe]::SendMessageBounded($tip,0x417,0,0,'read native preview foreground').ToInt32()
            if ($background -ne $Spec.background -or $foreground -ne $Spec.foreground) { throw 'Native hover preview colors do not match the configured values' }
            $paint = Wait-PreviewPixels $tip $ProcessId $radius $dpi $Spec
            $sample = $paint.sample
            $pixels = $paint.pixels
            $after = [QuickPasteProbe]::ReadTextBounded($tip,'confirm hover text stayed stable during capture')
            $afterRect = Get-ProbeRect $tip
            if ($after -cne $shown.text -or ($afterRect | ConvertTo-Json -Compress) -cne ($rect | ConvertTo-Json -Compress)) { throw 'Hover preview changed during its pixel capture' }
            $textBytes = [Text.Encoding]::UTF8.GetBytes($after)
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $hash = [BitConverter]::ToString($sha.ComputeHash($textBytes)).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
            $row = [ordered]@{fixtureId=$fixture.id; expectedPrefix=$fixture.prefix; text=$after; textSha256=$hash;
                pointer=$pointer; fixtureRowRect=$fixtureRowRect; window=$tip.ToInt64(); owner=$owner.ToInt64(); passiveHitTest=$passiveHitTest; font=$font; fontFieldsMatched=$fontFields.Count;
                actualDpi=$dpi; bounds=$rect; width=$width;height=$height;logicalRadius=$Spec.resolvedRadius;radiusPixels=$radius;
                regionType=$regionType;regionMatched=$regionMatches;background=$background;foreground=$foreground;border=$Spec.border;pixels=$pixels;paintWait=$paint.evidence;stableCapture=$true}
            $result.rows += $row
            if ($fixture.id -eq 2) { Save-PreviewSample $sample $Name; $result.file="$Name.png" }
        }
        if ($result.rows[0].textSha256 -eq $result.rows[1].textSha256 -or $result.rows[1].text.Contains('Alpha body')) { throw 'Hover preview retained the previous row contents' }
        Save-PreviewCheckpoint "$Name-leave-list"
        $popupRect = Get-ProbeRect $Popup
        $result.leavePointer = [QuickPasteProbe]::MoveCursorToPoint($Popup, $popupRect.Left+40, $popupRect.Top+5)
        $limit = [DateTime]::UtcNow.AddSeconds(3)
        while (@(Get-PreviewWindows $ProcessId).Count -gt 0) {
            if ([DateTime]::UtcNow -gt $limit) { throw 'Hover preview did not hide after the real pointer left the list' }
            Start-Sleep -Milliseconds 60
        }
        $result.hiddenAfterLeave=$true
        $result.activeFixture=$null
        $result.passed=$true
    } catch {
        $result.error=$_.Exception.ToString()
        $result.errorDetails=Get-PreviewFailureDetail $_
        if ($_.Exception.Data.Contains('previewPaint')) { $result.paintWait=$_.Exception.Data['previewPaint'] }
        try {
            $result.failureWindows=@([QuickPasteProbe]::VisibleWindowStates($ProcessId))
            $tips=@(Get-PreviewWindows $ProcessId)
            if ($tips.Count -eq 1) { Save-PreviewSample ([QuickPasteProbe]::CaptureWindowColors($tips[0],$tips[0])) $Name }
        } catch { $result.diagnosticError=$_.Exception.Message;$result.diagnosticErrorDetails=Get-PreviewFailureDetail $_ }
        throw
    }
    finally {
        try { [QuickPasteProbe]::RestoreCursor($savedCursor);$result.cursorAfterRestore=[QuickPasteProbe]::ReadCursor() }
        catch { $result.passed=$false;$result.cursorRestoreError=$_.Exception.ToString();$result.cursorRestoreErrorDetails=Get-PreviewFailureDetail $_;throw }
        finally {
            $script:previewChecks.Add($result)
            Save-PreviewCheckpoint "$Name-finished"
        }
    }
}

function Test-DescriptionFooterPixels($Sample, $WindowBounds, $FooterBounds, [int]$Dpi, [int]$Radius, [int]$Background) {
    # SS_SIMPLE leaves the unused footer pixels untouched under WS_CLIPCHILDREN.
    # Check the blank band below the metadata glyphs in the same saved desktop sample.
    if ($Dpi -lt 96 -or $Dpi -gt 960 -or $Radius -lt 0 -or
        $Sample.WindowWidth -ne $WindowBounds.Right-$WindowBounds.Left -or
        $Sample.WindowHeight -ne $WindowBounds.Bottom-$WindowBounds.Top -or
        $Radius -gt [math]::Min($Sample.WindowWidth,$Sample.WindowHeight)/2 -or
        $FooterBounds.Left -lt $WindowBounds.Left -or $FooterBounds.Right -gt $WindowBounds.Right -or
        $FooterBounds.Top -lt $WindowBounds.Top -or $FooterBounds.Right -le $FooterBounds.Left -or
        $FooterBounds.Bottom -le $FooterBounds.Top) {
        throw 'Invalid full-description footer sample or bounds'
    }
    [int]$inset = [math]::Max(2, [int][math]::Floor(2*$Dpi/96+0.5))
    [int]$left = $FooterBounds.Left-$WindowBounds.Left
    [int]$right = [math]::Min($FooterBounds.Right-$WindowBounds.Left, $Sample.WindowWidth-$Radius-$inset)
    [int]$bottom = [math]::Min($FooterBounds.Bottom-$WindowBounds.Top, $Sample.WindowHeight-$inset)
    [int]$top = $bottom-$inset
    [int]$minimumTop = $FooterBounds.Top-$WindowBounds.Top+[int][math]::Floor(14*$Dpi/96+0.5)
    if ($left -lt 0 -or $right -le $left -or $top -lt $minimumTop -or $top -lt 0 -or
        $bottom -gt $Sample.WindowHeight -or $bottom -gt $FooterBounds.Bottom-$WindowBounds.Top) {
        throw 'Invalid full-description footer blank-band geometry'
    }
    $band = [QuickPasteProbe+Rect]@{Left=$left;Top=$top;Right=$right;Bottom=$bottom}
    [int]$area = ($right-$left)*($bottom-$top)
    [int]$pixels = [QuickPasteProbe]::CountExactColorRect($Sample.WindowNativePixels,$Sample.WindowStride,$Sample.WindowWidth,$Sample.WindowHeight,$band,$Background)
    return [ordered]@{band=$band;bandArea=$area;backgroundPixels=$pixels;mismatchedPixels=($area-$pixels)}
}

function Test-DescriptionPreview([IntPtr]$Popup, [IntPtr]$List, [int]$ProcessId, [hashtable]$Spec) {
    Save-PreviewCheckpoint 'description-started'
    $result = [ordered]@{kind='description';name='preview-description';passed=$false;processId=$ProcessId;configuration=$Spec;error=$null}
    $dialog = [IntPtr]::Zero
    try {
        $row = [QuickPasteProbe]::ListItemRect($List,0,$ProcessId)
        [QuickPasteProbe]::PostClick($List,8,[int](($row.Top+$row.Bottom)/2))
        [QuickPasteProbe]::PostChecked($Popup,$ProcessId,0x111,32793,0,'open pure-text full description')
        $limit = [DateTime]::UtcNow.AddSeconds(5)
        do {
            $candidates = @(foreach ($window in [QuickPasteProbe]::ProcessWindows($ProcessId)) {
                $edit = [QuickPasteProbe]::GetDlgItem($window,1)
                if ($edit -ne [IntPtr]::Zero -and [QuickPasteProbe]::IsWindowVisible($edit) -and [QuickPasteProbe]::WindowClass($edit) -match 'RichEdit') { @{window=$window;edit=$edit} }
            })
            if ($candidates.Count -gt 1) { throw 'Multiple isolated full-description windows appeared' }
            if ($candidates.Count -eq 1) { break }
            if ([DateTime]::UtcNow -gt $limit) { throw 'Pure-text full description did not open' }
            Start-Sleep -Milliseconds 60
        } while ($true)
        $dialog = [IntPtr]$candidates[0].window
        $edit = [IntPtr]$candidates[0].edit
        $result.window=$dialog.ToInt64();$result.edit=$edit.ToInt64()
        $result.editClass=[QuickPasteProbe]::WindowClass($edit)
        $footer = [QuickPasteProbe]::GetDlgItem($dialog,3)
        [QuickPasteProbe]::RequireWindow($footer,$ProcessId,'inspect full-description metadata footer')
        $footerClass = [QuickPasteProbe]::WindowClass($footer)
        $footerStyle = [QuickPasteProbe]::GetWindowStyle($footer,-16)
        if ([QuickPasteProbe]::GetParent($footer) -ne $dialog -or $footerClass -cne 'Static' -or
            [QuickPasteProbe]::GetDlgCtrlID($footer) -ne 3 -or ($footerStyle -band 0x1F) -ne 12 -or ($footerStyle -band 0x80) -eq 0) {
            throw 'Full-description metadata footer must be a direct opaque, single-line Static child'
        }
        $footerBounds = Get-ProbeRect $footer
        $result.footer = [ordered]@{window=$footer.ToInt64();parent=$dialog.ToInt64();processId=$ProcessId;id=3;class=$footerClass;style=$footerStyle;bounds=$footerBounds;background=$Spec.background}
        $result.openWindows=@([QuickPasteProbe]::VisibleWindowStates($ProcessId))
        $bounds = Get-ProbeRect $dialog
        $editBounds = Get-ProbeRect $edit
        $dpi = [QuickPasteProbe]::GetDpiForWindow($dialog)
        $listDpi = [QuickPasteProbe]::GetDpiForWindow($List)
        $result.bounds=$bounds;$result.editBounds=$editBounds;$result.actualDpi=$dpi;$result.listDpi=$listDpi
        [int]$expectedFooterLeft = $editBounds.Left+[int][math]::Floor(19*$dpi/96+0.5)
        [int]$expectedFooterTop = $editBounds.Bottom+[int][math]::Floor(4*$dpi/96+0.5)
        [int]$expectedFooterBottom = $expectedFooterTop+[int][math]::Floor(20*$dpi/96+0.5)
        if ($footerBounds.Left -ne $expectedFooterLeft -or $footerBounds.Right -ne $editBounds.Right -or
            $footerBounds.Top -ne $expectedFooterTop -or $footerBounds.Bottom -ne $expectedFooterBottom) {
            throw 'Full-description footer geometry does not follow the actual edit layout'
        }
        $text = [QuickPasteProbe]::ReadTextBounded($edit,'read full-description synthetic plain text')
        $expectedText = "Preview Alpha 第一条`r`nAlpha body 唯一内容 A"
        if ($text -cne $expectedText) { throw 'Full description does not match the Unicode data fixture' }
        $listFont = [QuickPasteProbe]::ReadFont($List)
        $result.text=$text;$result.expectedText=$expectedText;$result.listFont=$listFont
        $expectedListHeight = -[int][math]::Floor(20*$listDpi/96+0.5)
        if ($listFont.FaceName -cne 'Consolas' -or $listFont.Height -ne $expectedListHeight -or $listFont.Weight -ne 500) { throw 'Full-description fixture did not load its nondefault list font' }
        # RichEdit exposes character formatting rather than a WM_GETFONT handle.
        # WM_SETFONT normalizes LOGFONT weights below bold to400.
        $result.fontReadMethod='EM_GETCHARFORMAT'
        $result.defaultFormat=[QuickPasteProbe]::ReadRichEditFormat($edit,$ProcessId,$false)
        $result.selectionFormat=[QuickPasteProbe]::ReadRichEditFormat($edit,$ProcessId,$true)
        [uint32]$requiredMask=3091202063 # CFM_FACE|SIZE|OFFSET|WEIGHT|CHARSET and four style flags
        $targetFontHeight=[int][math]::Floor(20*$dpi/96+0.5)
        $expectedTwips=[int][math]::Round($targetFontHeight*1440.0/$dpi,0,[MidpointRounding]::AwayFromZero)
        $expectedWeight=if ($listFont.Weight -ge 700) {700} else {400}
        $expectedEffects=if ($listFont.Weight -ge 700) {1} else {0}
        if ($listFont.Italic) {$expectedEffects=$expectedEffects -bor 2}
        if ($listFont.Underline) {$expectedEffects=$expectedEffects -bor 4}
        if ($listFont.StrikeOut) {$expectedEffects=$expectedEffects -bor 8}
        foreach ($scope in 'defaultFormat','selectionFormat') {
            $format=$result[$scope]
            if ($format.Size -ne 116 -or ($format.Mask -band $requiredMask) -ne $requiredMask -or
                $format.FaceName -cne $listFont.FaceName -or $format.HeightTwips -ne $expectedTwips -or
                $format.Weight -ne $expectedWeight -or $format.CharSet -ne $listFont.CharSet -or
                $format.PitchAndFamily -ne $listFont.PitchAndFamily -or ($format.Effects -band 15) -ne $expectedEffects -or
                $format.OffsetTwips -ne 0 -or ($format.Mask -band 0x40000000) -eq 0 -or
                ($format.Effects -band 0x40000000) -ne 0 -or $format.TextColor -ne $Spec.foreground) {
                throw "Plain full-description $scope does not match the effective list font and configured text color"
            }
        }
        $result.characterFieldsMatched=8
        Save-PreviewCheckpoint 'description-font-checked'
        [int]$width = $bounds.Right-$bounds.Left
        [int]$height = $bounds.Bottom-$bounds.Top
        $radius = [math]::Min([int][math]::Floor($Spec.resolvedRadius*$dpi/96+0.5),[int][math]::Floor([math]::Min($width,$height)/2))
        $region = [QuickPasteProbe]::CreateRectRgn(0,0,0,0)
        $expected = [QuickPasteProbe]::CreateRoundRectRgn(0,0,$width+1,$height+1,2*$radius,2*$radius)
        try {
            $regionType = [QuickPasteProbe]::GetWindowRgn($dialog,$region)
            $regionMatched = $regionType -eq 3 -and [QuickPasteProbe]::EqualRgn($region,$expected)
            if (!$regionMatched) { throw 'Full description did not follow the configured preview radius' }
        } finally { [void][QuickPasteProbe]::DeleteObject($region);[void][QuickPasteProbe]::DeleteObject($expected) }
        $roi = [QuickPasteProbe+Rect]@{Left=$editBounds.Left-$bounds.Left+3;Top=$editBounds.Top-$bounds.Top+3;Right=$editBounds.Right-$bounds.Left-20;Bottom=$editBounds.Bottom-$bounds.Top-20}
        $paint = Wait-PreviewPixels $dialog $ProcessId $radius $dpi $Spec $roi
        $sample = $paint.sample
        $backgroundPixels = $paint.pixels.BackgroundPixels
        $textPixels = $paint.pixels.TextPixels
        $roiArea = ($roi.Right-$roi.Left)*($roi.Bottom-$roi.Top)
        $afterBounds=Get-ProbeRect $dialog
        $afterEditBounds=Get-ProbeRect $edit
        if (($afterBounds | ConvertTo-Json -Compress) -cne ($bounds | ConvertTo-Json -Compress) -or ($afterEditBounds | ConvertTo-Json -Compress) -cne ($editBounds | ConvertTo-Json -Compress) -or [QuickPasteProbe]::ReadTextBounded($edit,'confirm description text stayed stable during capture') -cne $text) { throw 'Full description changed during its pixel capture' }
        if (((Get-ProbeRect $footer) | ConvertTo-Json -Compress) -cne ($footerBounds | ConvertTo-Json -Compress)) { throw 'Full-description footer moved during its pixel capture' }
        $footerPixels = Test-DescriptionFooterPixels $sample $bounds $footerBounds $dpi $radius $Spec.background
        foreach ($field in 'band','bandArea','backgroundPixels','mismatchedPixels') { $result.footer[$field]=$footerPixels[$field] }
        if ($result.footer.mismatchedPixels -ne 0) { throw "Full-description footer contains $($result.footer.mismatchedPixels) unpainted blank-band pixels" }
        Save-PreviewSample $sample 'preview-description'
        $result.window=$dialog.ToInt64();$result.edit=$edit.ToInt64();$result.text=$text;$result.expectedText=$expectedText
        $result.actualDpi=$dpi;$result.bounds=$bounds;$result.width=$width;$result.height=$height
        $result.editBounds=$editBounds
        $result.logicalRadius=$Spec.resolvedRadius;$result.radiusPixels=$radius;$result.regionType=$regionType;$result.regionMatched=$regionMatched
        $result.bodyRoi=$roi;$result.bodyRoiArea=$roiArea;$result.backgroundPixels=$backgroundPixels;$result.textPixels=$textPixels
        $result.background=$Spec.background;$result.foreground=$Spec.foreground;$result.file='preview-description.png'
        $result.paintWait=$paint.evidence
        $result.passed=$true
    } catch {
        $result.error=$_.Exception.ToString();$result.errorDetails=Get-PreviewFailureDetail $_
        if ($_.Exception.Data.Contains('previewPaint')) { $result.paintWait=$_.Exception.Data['previewPaint'] }
        try {
            $result.failureWindows=@([QuickPasteProbe]::VisibleWindowStates($ProcessId))
            if ($dialog -ne [IntPtr]::Zero -and [QuickPasteProbe]::IsWindowVisible($dialog)) {
                $result.failureCapture=Save-PreviewJointDesktop @($dialog) $ProcessId 'preview-description-failed'
            }
        } catch { $result.failureCaptureError=$_.Exception.ToString() }
        throw
    }
    finally {
        try {
            if ($dialog -ne [IntPtr]::Zero -and [QuickPasteProbe]::IsWindowVisible($dialog)) {
                [QuickPasteProbe]::PostChecked($dialog,$ProcessId,0x10,0,0,'close isolated full description')
                Wait-ColorWindowClosed $dialog $ProcessId 'close isolated full description'
            }
            $result.closedAfterCheck=($dialog -eq [IntPtr]::Zero -or -not [QuickPasteProbe]::IsWindowVisible($dialog))
        } catch { $result.passed=$false;$result.closeError=$_.Exception.ToString();$result.closeErrorDetails=Get-PreviewFailureDetail $_;throw }
        finally {
            $script:previewChecks.Add($result)
            Save-PreviewCheckpoint 'description-finished'
        }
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
    Save-PreviewCheckpoint 'advanced-parent-before'
    $parentBounds = Get-ProbeRect $options
    $work = [QuickPasteProbe]::GetDragWorkArea()
    if (-not [QuickPasteProbe]::MoveWindow($options,$work.Left+20,$work.Top+20,$parentBounds.Right-$parentBounds.Left,$parentBounds.Bottom-$parentBounds.Top,$true)) { throw 'Cannot position the isolated Options parent' }
    $beforeStates = @([QuickPasteProbe]::VisibleWindowStates($ProcessId))
    $modalResult = [ordered]@{kind='advanced-modal';name='preview-options';passed=$false;processId=$ProcessId;
        parent=$options.ToInt64();parentEnabledBefore=[QuickPasteProbe]::IsWindowEnabled($options);beforeWindows=$beforeStates;
        before=(Save-PreviewJointDesktop @($options) $ProcessId 'preview-options-before');error=$null}
    if (!$modalResult.parentEnabledBefore) { throw 'Options parent was already disabled before Advanced opened' }
    [void][QuickPasteProbe]::PostMessage($advancedButton, 0xF5, 0, 0) # BM_CLICK
    $limit = [DateTime]::UtcNow.AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 100
        $dialogs = @([QuickPasteProbe]::ProcessWindows($ProcessId) | Where-Object { (Get-ProbeText $_) -eq $translated.AdvancedOptionsTitle })
        if ([DateTime]::UtcNow -gt $limit) { throw 'Translated advanced dialog did not open' }
    } until ($dialogs.Count -eq 1)
    $dialog = $dialogs[0]
    try {
        Save-PreviewCheckpoint 'advanced-parent-modal'
        $dialogBounds = Get-ProbeRect $dialog
        [int]$dialogWidth = $dialogBounds.Right-$dialogBounds.Left
        [int]$dialogHeight = $dialogBounds.Bottom-$dialogBounds.Top
        $dialogX = [math]::Min($work.Left+120,$work.Right-$dialogWidth)
        $dialogY = [math]::Min($work.Top+80,$work.Bottom-$dialogHeight)
        if (-not [QuickPasteProbe]::MoveWindow($dialog,$dialogX,$dialogY,$dialogWidth,$dialogHeight,$true)) { throw 'Cannot reveal the isolated Options parent beside Advanced' }
        [void][QuickPasteProbe]::SendMessageBounded($dialog,0,0,0,'wait for isolated Advanced initialization')
        $duringStates = @([QuickPasteProbe]::VisibleWindowStates($ProcessId))
        $extraDimmers = @($duringStates | Where-Object { $_.Window -notin $beforeStates.Window -and ($_.ExtendedStyle -band 0x800A0) -eq 0x800A0 })
        $modalResult.dialog=$dialog.ToInt64()
        $modalResult.parentDisabledDuring=-not [QuickPasteProbe]::IsWindowEnabled($options)
        $modalResult.duringWindows=$duringStates
        $modalResult.extraLayeredDimmers=$extraDimmers
        $modalResult.during=Save-PreviewJointDesktop @($options,$dialog) $ProcessId 'preview-options-advanced'
        if (!$modalResult.parentDisabledDuring -or $extraDimmers.Count -ne 0) { throw 'Advanced modal ownership failed or an extra layered transparent dimmer was created' }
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
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, 'Pasted indicator')
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-color-english-search').Dispose()
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, '已粘贴竖条')
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-color-chinese-search').Dispose()
        $script:probeResults.Add([ordered]@{name='advanced-chinese'; actualDpi=[QuickPasteProbe]::GetDpiForWindow($dialog);
            title=(Get-ProbeText $dialog); translatedControls=3; searchTerms=@('Web search', '圆角', 'Pasted indicator', '已粘贴竖条');
            propertyRowsAndSearchSelection='Captured for visual inspection; not asserted through inaccessible MFC row internals'})
    } catch { $modalResult.error=$_.Exception.ToString();$modalResult.errorDetails=Get-PreviewFailureDetail $_;throw }
    finally {
        [void][QuickPasteProbe]::PostMessage($dialog, 0x111, 2, 0) # Cancel without saving
        try {
            $limit = [DateTime]::UtcNow.AddSeconds(5)
            while ([QuickPasteProbe]::IsWindowVisible($dialog) -or -not [QuickPasteProbe]::IsWindowEnabled($options)) {
                if ([DateTime]::UtcNow -gt $limit) { throw 'Advanced did not close and restore its Options parent' }
                Start-Sleep -Milliseconds 60
            }
            [void][QuickPasteProbe]::SendMessageBounded($options,0,0,0,'wait for restored Options parent')
            $afterStates = @([QuickPasteProbe]::VisibleWindowStates($ProcessId))
            $remainingDimmers = @($afterStates | Where-Object { $_.Window -notin $beforeStates.Window -and ($_.ExtendedStyle -band 0x800A0) -eq 0x800A0 })
            $modalResult.parentEnabledAfter=[QuickPasteProbe]::IsWindowEnabled($options)
            $modalResult.afterWindows=$afterStates
            $modalResult.remainingLayeredDimmers=$remainingDimmers
            $modalResult.after=Save-PreviewJointDesktop @($options) $ProcessId 'preview-options-restored'
            if ($remainingDimmers.Count -ne 0) { throw 'Advanced left a layered dimmer after closing' }
            $modalResult.passed=($null -eq $modalResult.error)
        } catch {
            if ($null -eq $modalResult.error) { $modalResult.error=$_.Exception.ToString();$modalResult.errorDetails=Get-PreviewFailureDetail $_ }
            $script:previewFailures.Add('advanced-modal-restore: '+$_.Exception.Message)
            throw
        } finally {
            $script:previewChecks.Add($modalResult)
            Save-PreviewCheckpoint 'advanced-parent-finished'
            [void][QuickPasteProbe]::PostMessage($options, 0x10, 0, 0) # WM_CLOSE
        }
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

function Save-FastResizePng($Drag, $Frame, [string]$Path) {
    $image = [Drawing.Bitmap]::new($Drag.Width, $Drag.Height, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $locked = $image.LockBits([Drawing.Rectangle]::new(0,0,$Drag.Width,$Drag.Height), [Drawing.Imaging.ImageLockMode]::WriteOnly, $image.PixelFormat)
        try { [Runtime.InteropServices.Marshal]::Copy($Frame.Pixels,0,$locked.Scan0,$Frame.Pixels.Length) }
        finally { $image.UnlockBits($locked) }
        $image.Save($Path,[Drawing.Imaging.ImageFormat]::Png)
    } finally { $image.Dispose() }
}

function Get-FastResizeFramePhase($Frame, $Drag) {
    if ($Frame.StartMs -lt $Drag.MotionStartMs -or $Frame.EndMs -gt $Drag.MotionEndMs) {
        if ($Drag.ButtonUpMs -ge 0 -and $Frame.StartMs -ge $Drag.ButtonUpMs) { return 'postRelease' }
        return 'outside'
    }
    foreach ($hold in $Drag.PeakHolds) {
        if ($Frame.StartMs -ge $hold.StartMs -and $Frame.EndMs -le $hold.EndMs) { return 'hold' }
    }
    foreach ($hold in $Drag.PeakHolds) {
        if ($Frame.StartMs -lt $hold.EndMs -and $Frame.EndMs -gt $hold.StartMs) { return 'overlap' }
    }
    return 'moving'
}

function Convert-FastResizeTraceSnapshot($Trace) {
    $result = [ordered]@{}
    foreach ($field in 'ReadStartTick','ReadEndTick','SequenceBefore','SequenceAfter','Version','Frequency','PublishFailures',
        'LayoutBegin','LayoutDone','LayoutTick','LayoutWidth','LayoutHeight','NcDone','NcTick','NcWidth','NcHeight',
        'ClientDone','ClientTick','ClientWidth','ClientHeight','PositionDone','PositionTick','PositionWidth','PositionHeight') {
        $key = $field.Substring(0,1).ToLowerInvariant()+$field.Substring(1)
        $result[$key] = [long]$Trace.$field
    }
    $result['consistent'] = $Trace.SequenceBefore -eq $Trace.SequenceAfter -and ($Trace.SequenceBefore -band 1) -eq 0
    return $result
}

function Convert-FastResizeFrame($Frame, [int]$Index, [string]$Phase='baseline') {
    $result = [ordered]@{index=$Index;startMs=$Frame.StartMs;endMs=$Frame.EndMs;sizeBefore=$Frame.SizeBefore;sizeAfter=$Frame.SizeAfter;before=$Frame.Before;after=$Frame.After;
        geometryBeforeMs=$Frame.GeometryBeforeMs;blitEndMs=$Frame.BlitEndMs;flushEndMs=$Frame.FlushEndMs;copyEndMs=$Frame.CopyEndMs;motionPhase=$Phase;
        geometryRace=$Frame.GeometryRace;checkedPixels=$Frame.CheckedPixels;edgePixels=$Frame.EdgePixels;exposedPixels=$Frame.ExposedPixels;baselineExpandedPixels=$Frame.BaselineExpandedPixels;
        blackPatch=$Frame.BlackPatch;edgeBlackPatch=$Frame.EdgeBlackPatch;exposedBlackPatch=$Frame.ExposedBlackPatch;baselineExpandedBlackPatch=$Frame.BaselineExpandedBlackPatch;blackBounds=$Frame.BlackBounds}
    if ($null -ne $Frame.TraceBefore -or $null -ne $Frame.TraceAfter) {
        $result['productTrace'] = [ordered]@{startTick=[long]$Frame.StartTick;blitStartTick=[long]$Frame.BlitStartTick;blitEndTick=[long]$Frame.BlitEndTick;endTick=[long]$Frame.EndTick;
            before=$(if ($null -ne $Frame.TraceBefore) { Convert-FastResizeTraceSnapshot $Frame.TraceBefore } else { $null });
            after=$(if ($null -ne $Frame.TraceAfter) { Convert-FastResizeTraceSnapshot $Frame.TraceAfter } else { $null })}
    }
    if ($Frame.CaptureTiming -and $null -eq $Frame.TraceBefore -and $null -eq $Frame.TraceAfter) {
        $result['captureTiming'] = [ordered]@{startTick=[long]$Frame.StartTick;blitStartTick=[long]$Frame.BlitStartTick;blitEndTick=[long]$Frame.BlitEndTick;endTick=[long]$Frame.EndTick}
    }
    return $result
}

function Get-FastResizeTraceErrors($Drag, [object[]]$Frames) {
    $errors = [Collections.Generic.List[string]]::new()
    if ($Drag.TraceFrequency -ne [Diagnostics.Stopwatch]::Frequency -or $Drag.TraceFrequency -le 0 -or $Drag.ClockOriginTick -le 0) { $errors.Add('Invalid product trace QPC clock metadata') }
    $allFrames = @((Convert-FastResizeFrame $Drag.Baseline -1)) + @($Frames)
    [int]$coherentFrames = 0
    [long]$previousEnd = 0
    [long]$previousSequence = -1
    foreach ($frame in $allFrames) {
        $trace = $frame.productTrace
        if ($null -eq $trace -or $null -eq $trace.before -or $null -eq $trace.after) { $errors.Add("Missing product trace snapshots at frame $($frame.index)"); continue }
        [bool]$integerFields = $true
        foreach ($field in 'startTick','blitStartTick','blitEndTick','endTick') { if ($trace[$field] -isnot [long]) { $integerFields = $false } }
        foreach ($snapshot in @($trace.before,$trace.after)) {
            foreach ($field in 'readStartTick','readEndTick','sequenceBefore','sequenceAfter','version','frequency','publishFailures',
                'layoutBegin','layoutDone','layoutTick','layoutWidth','layoutHeight','ncDone','ncTick','ncWidth','ncHeight',
                'clientDone','clientTick','clientWidth','clientHeight','positionDone','positionTick','positionWidth','positionHeight') {
                if ($snapshot[$field] -isnot [long]) { $integerFields = $false }
            }
        }
        if (!$integerFields) { $errors.Add("Invalid product trace integer fields at frame $($frame.index)"); continue }
        if ($trace.startTick -le 0 -or $trace.startTick -gt $trace.before.readStartTick -or $trace.before.readStartTick -gt $trace.before.readEndTick -or
            $trace.before.readEndTick -gt $trace.blitStartTick -or $trace.blitStartTick -gt $trace.blitEndTick -or $trace.blitEndTick -gt $trace.after.readStartTick -or
            $trace.after.readStartTick -gt $trace.after.readEndTick -or $trace.after.readEndTick -gt $trace.endTick -or
            ($frame.index -ge 0 -and ($trace.startTick -lt $Drag.ClockOriginTick -or $trace.startTick -lt $previousEnd))) { $errors.Add("Invalid product trace QPC ordering at frame $($frame.index)") }
        if ($frame.index -ge 0) { $previousEnd = $trace.endTick }
        foreach ($snapshot in @($trace.before,$trace.after)) {
            [bool]$expectedConsistent = $snapshot.sequenceBefore -eq $snapshot.sequenceAfter -and ($snapshot.sequenceBefore -band 1) -eq 0
            if ($snapshot.consistent -isnot [bool] -or $snapshot.consistent -ne $expectedConsistent -or $snapshot.sequenceBefore -lt 0 -or $snapshot.sequenceAfter -lt 0) { $errors.Add("Invalid product trace publication sequence at frame $($frame.index)") }
            if ($snapshot.sequenceAfter -lt $snapshot.sequenceBefore -or $snapshot.sequenceBefore -lt $previousSequence) { $errors.Add("Product trace publication sequence moved backwards at frame $($frame.index)") }
            $previousSequence = $snapshot.sequenceAfter
            if ($snapshot.version -ne 1 -or $snapshot.frequency -ne $Drag.TraceFrequency) { $errors.Add("Invalid product trace version or frequency at frame $($frame.index)") }
            if ($snapshot.publishFailures -ne 0) { $errors.Add("Product trace publication failed at frame $($frame.index)") }
            if ($expectedConsistent) {
                if ($snapshot.layoutBegin -lt 0 -or $snapshot.layoutDone -lt 0 -or $snapshot.layoutDone -gt $snapshot.layoutBegin) { $errors.Add("Invalid product trace layout sequence at frame $($frame.index)") }
                foreach ($event in 'layout','nc','client','position') {
                    if ($snapshot[($event+'Done')] -le 0 -or $snapshot[($event+'Tick')] -le 0 -or $snapshot[($event+'Tick')] -gt $snapshot.readEndTick -or
                        $snapshot[($event+'Width')] -le 0 -or $snapshot[($event+'Height')] -le 0) { $errors.Add("Invalid product trace $event completion at frame $($frame.index)") }
                }
            }
        }
        if ($frame.index -ge 0 -and $trace.before.consistent -and $trace.after.consistent -and
            $trace.before.sequenceAfter -eq $trace.after.sequenceBefore -and
            $trace.before.layoutBegin -eq $trace.before.layoutDone -and $trace.after.layoutBegin -eq $trace.after.layoutDone) { $coherentFrames++ }
    }
    if ($coherentFrames -lt 2) { $errors.Add('Too few coherent unchanged product trace samples') }
    return $errors.ToArray()
}

function Get-FastResizeMedian([double[]]$Values) {
    $sorted = @($Values | Sort-Object)
    if (!$sorted.Count) { return 0 }
    [int]$middle = [math]::Floor($sorted.Count/2)
    if ($sorted.Count%2) { return $sorted[$middle] }
    return ($sorted[$middle-1]+$sorted[$middle])/2
}

function Get-ResizeDiagnosticState([IntPtr]$Window) {
    return [ordered]@{
        modeProperty=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticMode').ToInt64();
        applyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticApply').ToInt64();
        ncApplyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticNcApply').ToInt64();
        noCopyApplyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticNoCopyApply').ToInt64();
        flushApplyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticFlushApply').ToInt64();
        postPosApplyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticPostPosApply').ToInt64();
        compositedApplyCount=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticCompositedApply').ToInt64();
        compositedProperty=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeDiagnosticComposited').ToInt64();
        compositedStyle=([QuickPasteProbe]::GetWindowStyle($Window,-20) -band 0x02000000) -ne 0;
        tracePublishFailures=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeTracePublishFailures').ToInt64();
        baseNcProperty=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeBaseNcResult').ToInt64();
        effectiveNcProperty=[QuickPasteProbe]::GetProp($Window,'Ditto.Probe.ResizeEffectiveNcResult').ToInt64()
    }
}

function Get-ResizeDiagnosticErrors($Before, $After, [ValidateRange(0,6)][int]$Mode) {
    $errors = [Collections.Generic.List[string]]::new()
    if ($Before.modeProperty -ne $Mode+1 -or $After.modeProperty -ne $Mode+1) { $errors.Add('Resize diagnostic mode property did not match the requested mode') }
    if ($Mode -eq 0) {
        if ($Before.applyCount -ne 0 -or $After.applyCount -ne 0) { $errors.Add('Baseline diagnostic mode unexpectedly applied an override') }
    } elseif ($After.applyCount -le $Before.applyCount) { $errors.Add('Requested resize diagnostic path was not applied during this case') }
    $activeBranches = switch ($Mode) { 1 { @('noCopyApplyCount') } 2 { @('ncApplyCount') } 3 { @('ncApplyCount','noCopyApplyCount') } 4 { @('flushApplyCount') } 5 { @('postPosApplyCount') } 6 { @('compositedApplyCount') } default { @() } }
    [long]$branchBefore = 0
    [long]$branchAfter = 0
    foreach ($branch in 'ncApplyCount','noCopyApplyCount','flushApplyCount','postPosApplyCount','compositedApplyCount') {
        [long]$delta = $After[$branch]-$Before[$branch]
        $branchBefore += $Before[$branch]
        $branchAfter += $After[$branch]
        if (($branch -in $activeBranches -and $delta -le 0) -or ($branch -notin $activeBranches -and $delta -ne 0)) { $errors.Add("Resize diagnostic branch delta mismatch: $branch") }
    }
    if ($Before.applyCount -ne $branchBefore -or $After.applyCount -ne $branchAfter) { $errors.Add('Resize diagnostic total count does not equal the five branch counts') }
    foreach ($state in @($Before,$After)) {
        if ($state.tracePublishFailures -ne 0) { $errors.Add('Resize product trace publication failure was recorded') }
        if ($state.compositedStyle -isnot [bool] -or $state.compositedStyle -ne ($Mode -eq 6) -or
            $state.compositedProperty -ne $(if ($Mode -eq 6) { 1 } else { 0 })) { $errors.Add('Resize diagnostic composited style or property mismatch') }
    }
    if ($After.baseNcProperty -lt 1 -or $After.effectiveNcProperty -lt 1) {
        $errors.Add('Missing resize diagnostic nonclient result properties')
    } else {
        [long]$baseResult = $After.baseNcProperty-1
        [long]$effectiveResult = $After.effectiveNcProperty-1
        if ($Mode -in 2,3) {
            if (($effectiveResult -band 0x300) -ne 0x300) { $errors.Add('Diagnostic WVR_REDRAW result was not observed') }
        } elseif ($effectiveResult -ne $baseResult) { $errors.Add('Unexpected diagnostic change to the nonclient result') }
    }
    return $errors.ToArray()
}

function Test-FastDesktopResize([IntPtr]$Window, [string]$Configuration, [int]$LogicalRadius,
    [string]$OutputDirectory = '', [ValidateNotNullOrEmpty()][ValidateSet('left','right','top','bottom')][string[]]$Edges = @('left','right','top','bottom'),
    [ValidateNotNullOrEmpty()][ValidateSet(24,48)][int[]]$StepPixels = @(24,48), [Nullable[int]]$DiagnosticMode = $null, [switch]$CaptureTimingOnly, [switch]$CornerBackdrop, [switch]$SlowProfile) {
    if ($null -ne $DiagnosticMode -and $DiagnosticMode -notin 0..6) { throw 'Invalid resize diagnostic mode' }
    if ($CaptureTimingOnly -and $null -ne $DiagnosticMode) { throw 'Timing-only control capture cannot use a Ditto diagnostic mode' }
    if ($SlowProfile -and (!$CornerBackdrop -or $StepPixels.Count -ne 1 -or $StepPixels[0] -ne 24)) { throw 'Slow resize requires the separate corner suite and 24-pixel steps' }
    if ($CornerBackdrop -and ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $CaptureTimingOnly)) { throw 'Corner backdrop requires an isolated hosted product probe' }
    $folder = if ($OutputDirectory) { $OutputDirectory } else { Join-Path $PWD 'checks/fast-resize' }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    if ($null -eq $script:fastResizeCases) { $script:fastResizeCases = [Collections.Generic.List[object]]::new() }
    $failures = [Collections.Generic.List[string]]::new()
    $work = [QuickPasteProbe]::GetDragWorkArea()
    $bounds = [QuickPasteProbe]::FitDragBounds($work)
    [int]$dpi = [QuickPasteProbe]::GetDpiForWindow($Window)
    [int]$radius = [math]::Floor($LogicalRadius*$dpi/96+0.5)
    $targetNumbers = @{left=10;right=11;top=12;bottom=15}
    foreach ($edge in $Edges) {
        $target = @($targetNumbers[$edge],$edge)
        foreach ($stepSize in $StepPixels) {
            $profile = if ($SlowProfile) { @(24,100,100) } elseif ($stepSize -eq 24) { @(24,12,600) } else { @(48,6,1200) }
            $name = "fast-$Configuration-$($target[1])-$($profile[0])"
            if ($CornerBackdrop) { $name = "corner-$(if ($SlowProfile) {'slow'} else {'fast'})-$Configuration-$($target[1])" }
            [int]$expectedSteps = if ($SlowProfile) { 48 } else { 192 }
            $drag = $null
            $backdrop = $null
            $backdropCase = $null
            $cornerErrors = [Collections.Generic.List[string]]::new()
            [bool]$cornerCleanupSafe = !$CornerBackdrop
            [bool]$cornerHelperEntered = $false
            try {
                [ordered]@{stage='started';name=$name;completedCases=$script:fastResizeCases.Count} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $folder 'progress.json') -Encoding utf8
                if (![QuickPasteProbe]::MoveWindow($Window,$bounds.Left,$bounds.Top,($bounds.Right-$bounds.Left),($bounds.Bottom-$bounds.Top),$true)) { throw 'Cannot position fast resize fixture' }
                Start-Sleep -Milliseconds 120
                if ($CornerBackdrop) {
                    $cornerHelperEntered = $true
                    $backdropCase = New-CornerBackdropCase $Window $folder $name ([int]$target[0])
                    $backdrop = $backdropCase.session
                }
                if ($null -ne $DiagnosticMode) { $diagnosticBefore = Get-ResizeDiagnosticState $Window }
                $drag = if ($CornerBackdrop) {
                    [QuickPasteProbe]::FastResizeDesktop($Window,$target[0],$profile[0],$profile[1],$radius,($null -ne $DiagnosticMode),$false,[bool]$SlowProfile)
                } elseif ($null -ne $DiagnosticMode) {
                    [QuickPasteProbe]::FastResizeDesktop($Window,$target[0],$profile[0],$profile[1],$radius,$true)
                } elseif ($CaptureTimingOnly) {
                    [QuickPasteProbe]::FastResizeDesktop($Window,$target[0],$profile[0],$profile[1],$radius,$false,$true)
                } else { [QuickPasteProbe]::FastResizeDesktop($Window,$target[0],$profile[0],$profile[1],$radius) }
                if ($null -ne $DiagnosticMode) { $diagnosticAfter = Get-ResizeDiagnosticState $Window }
                $archiveName = "$name.frames.bgr.gz"
                $archivePath = Join-Path $folder $archiveName
                [QuickPasteProbe]::SaveFastFrameArchive($drag,$archivePath)
                $images = [Collections.Generic.List[object]]::new()
                $baselineName = "$name.baseline.png"
                Save-FastResizePng $drag $drag.Baseline (Join-Path $folder $baselineName)
                $images.Add([ordered]@{file=$baselineName;index=-1;sha256=(Get-FileHash -LiteralPath (Join-Path $folder $baselineName) -Algorithm SHA256).Hash.ToLowerInvariant()})
                $selected = [Collections.Generic.SortedSet[int]]::new()
                if ($drag.Frames.Length) { [void]$selected.Add(0);[void]$selected.Add($drag.Frames.Length-1) }
                [int]$anomalies = 0
                for ($index=0;$index -lt $drag.Frames.Length;$index++) {
                    if ($drag.Frames[$index].BlackPatch -and $anomalies -lt 16) { [void]$selected.Add($index);$anomalies++ }
                }
                foreach ($index in $selected) {
                    $suffix = if ($index -eq 0) { 'first' } elseif ($index -eq $drag.Frames.Length-1) { 'last' } else { 'failure-{0:D3}' -f $index }
                    $imageName = "$name.$suffix.png"
                    Save-FastResizePng $drag $drag.Frames[$index] (Join-Path $folder $imageName)
                    $images.Add([ordered]@{file=$imageName;index=$index;sha256=(Get-FileHash -LiteralPath (Join-Path $folder $imageName) -Algorithm SHA256).Hash.ToLowerInvariant()})
                }
                $frames = @(for ($index=0;$index -lt $drag.Frames.Length;$index++) { Convert-FastResizeFrame $drag.Frames[$index] $index (Get-FastResizeFramePhase $drag.Frames[$index] $drag) })
                $gaps = @(for ($index=1;$index -lt $frames.Count;$index++) { $frames[$index].startMs-$frames[$index-1].startMs })
                [long]$motionDuration = $drag.MotionEndMs-$drag.MotionStartMs
                [double]$averageSpeed = if ($motionDuration -gt 0) { 1000.0*$drag.MotionPixels/$motionDuration } else { 0 }
                $errors = [Collections.Generic.List[string]]::new()
                if ($null -ne $DiagnosticMode) {
                    foreach ($failure in @(Get-ResizeDiagnosticErrors $diagnosticBefore $diagnosticAfter ([int]$DiagnosticMode))) { $errors.Add($failure) }
                    foreach ($failure in @(Get-FastResizeTraceErrors $drag $frames)) { $errors.Add($failure) }
                }
                if ($drag.InputError) { $errors.Add($drag.InputError) }
                if ($drag.CaptureError) { $errors.Add($drag.CaptureError) }
                if (!$drag.FullWindowDragging -or !$drag.EnteredBeforeMovement -or $drag.InputSteps.Length -ne $expectedSteps) { $errors.Add('Incomplete real fast mouse trajectory') }
                if (@($drag.InputSteps | Where-Object { !$_.LeftButtonDown -or $_.ActualX -ne $_.RequestedX -or $_.ActualY -ne $_.RequestedY }).Count) { $errors.Add('Fast cursor or held-button mismatch') }
                [int]$stepsPerCycle = $expectedSteps/$drag.Cycles
                [int]$holdIndex = 0
                [bool]$invalidHolds = $drag.PeakHolds.Length -ne 6
                foreach ($hold in $drag.PeakHolds) {
                    $holdIndex++
                    [int]$expectedCycle = $holdIndex*$drag.HoldEveryCycles
                    [int]$expectedStep = ($expectedCycle-1)*$stepsPerCycle+96/$drag.StepPixels
                    if ($hold.Cycle -ne $expectedCycle -or $hold.Step -ne $expectedStep -or $hold.Offset -ne 96 -or
                        $hold.StartMs -lt $drag.MotionStartMs -or $hold.EndMs -gt $drag.MotionEndMs -or $hold.EndMs-$hold.StartMs -lt $drag.HoldDurationMs -or
                        !$hold.LeftButtonDownStart -or !$hold.LeftButtonDownEnd -or $hold.StartCursor.X -ne $hold.Requested.X -or $hold.StartCursor.Y -ne $hold.Requested.Y -or
                        $hold.EndCursor.X -ne $hold.Requested.X -or $hold.EndCursor.Y -ne $hold.Requested.Y -or
                        ![QuickPasteProbe]::SameFastBounds($hold.EndBounds,[QuickPasteProbe]::FastPeakBounds($drag.Before,$drag.HitTest))) { $invalidHolds = $true }
                }
                if ($invalidHolds) { $errors.Add('Incomplete or invalid held-button peak observation intervals') }
                if ($drag.BufferExhausted -or $frames.Count -lt 40) { $errors.Add('Insufficient continuous fast desktop samples or full frame buffer') }
                if ($averageSpeed -lt $profile[2]) { $errors.Add("Actual fast motion speed $averageSpeed px/s is below $($profile[2]) px/s") }
                if ($drag.Baseline.BlackPatch -or $drag.Baseline.GeometryRace -or $drag.Baseline.CheckedPixels -lt 50000) { $errors.Add('Invalid stable bright-theme baseline') }
                if ($drag.MessageDeltas['WM_ENTERSIZEMOVE'] -ne 1 -or $drag.MessageDeltas['WM_EXITSIZEMOVE'] -ne 1 -or $drag.MessageDeltas['WM_SIZE'] -lt 10 -or $drag.LiveResizePaint -lt 1) { $errors.Add('Real modal resize or synchronous live-paint path was not exercised') }
                [int]$blackFrames = @($frames | Where-Object blackPatch).Count
                [int]$edgeBlackFrames = @($frames | Where-Object edgeBlackPatch).Count
                [int]$exposedBlackFrames = @($frames | Where-Object exposedBlackPatch).Count
                [int]$baselineExpandedBlackFrames = @($frames | Where-Object baselineExpandedBlackPatch).Count
                [int]$raceFrames = @($frames | Where-Object geometryRace).Count
                [long]$exposedPixels = 0
                [long]$checkedPixels = 0
                [long]$baselineExpandedPixels = 0
                foreach ($frame in $frames) { $exposedPixels += $frame.exposedPixels; $checkedPixels += $frame.checkedPixels; $baselineExpandedPixels += $frame.baselineExpandedPixels }
                $motionFrames = @($frames | Where-Object { $_.startMs -ge $drag.MotionStartMs -and $_.endMs -le $drag.MotionEndMs })
                $motionStable = @($motionFrames | Where-Object { !$_.geometryRace })
                $movingFrames = @($frames | Where-Object { $_.motionPhase -eq 'moving' })
                $holdFrames = @($frames | Where-Object { $_.motionPhase -eq 'hold' })
                $holdOverlapFrames = @($frames | Where-Object { $_.motionPhase -eq 'overlap' })
                $outsideMotionFrames = @($frames | Where-Object { $_.motionPhase -in 'outside','postRelease' })
                $postReleaseFrames = @($frames | Where-Object { $_.motionPhase -eq 'postRelease' })
                [long]$motionStableExposedPixels = 0
                [long]$motionStableBaselineExpandedPixels = 0
                foreach ($frame in $motionStable) { $motionStableExposedPixels += $frame.exposedPixels; $motionStableBaselineExpandedPixels += $frame.baselineExpandedPixels }
                [int]$motionStableExposureFrames = @($motionStable | Where-Object {$_.exposedPixels -gt 0}).Count
                [int]$motionStableBaselineExpandedFrames = @($motionStable | Where-Object {$_.baselineExpandedPixels -gt 0}).Count
                [double]$medianGap = Get-FastResizeMedian $gaps
                [double]$maxGap = if ($gaps.Count) { ($gaps | Measure-Object -Maximum).Maximum } else { 0 }
                if ($blackFrames) { $errors.Add("Solid near-black patches in $blackFrames native desktop frames") }
                if ($motionFrames.Count -lt 30 -or $movingFrames.Count -lt 30 -or $motionStable.Count -lt 10 -or $motionStableBaselineExpandedPixels -lt 1000 -or $motionStableBaselineExpandedFrames -lt 4) { $errors.Add('Too little moving-frame or stable baseline-expanded coverage during the held-button resize interval') }
                if ($medianGap -gt 40 -or $maxGap -gt 150) { $errors.Add('Fast desktop sampling was too coarse') }
                if ($drag.ButtonUpMs -lt $drag.MotionEndMs -or $postReleaseFrames.Count -lt 2 -or !$frames.Count -or
                    $frames[-1].endMs -lt $drag.ButtonUpMs+200 -or $frames[-1].geometryRace -or
                    ![QuickPasteProbe]::SameFastBounds($drag.Frames[-1].After,$drag.Before)) { $errors.Add('Incomplete or unstable post-release desktop observation') }
                [int]$initialWidth = $drag.Before.Right-$drag.Before.Left
                [int]$initialHeight = $drag.Before.Bottom-$drag.Before.Top
                [int]$maxWidthChange = 0
                [int]$maxHeightChange = 0
                foreach ($step in $drag.InputSteps) {
                    $maxWidthChange = [math]::Max($maxWidthChange,[math]::Abs($step.WindowWidth-$initialWidth))
                    $maxHeightChange = [math]::Max($maxHeightChange,[math]::Abs($step.WindowHeight-$initialHeight))
                }
                if (($target[0] -in 10,11 -and $maxWidthChange -lt 48) -or ($target[0] -in 12,15 -and $maxHeightChange -lt 48)) { $errors.Add('Fast mouse input did not resize the expected dimension') }
                $result = [ordered]@{schemaVersion=2;name=$name;configuration=$Configuration;actualDpi=$dpi;hitTest=$target[0];
                    profile=[ordered]@{stepPixels=$drag.StepPixels;stepDelayMs=$drag.StepDelayMs;amplitude=96;cycles=$drag.Cycles;totalSteps=$expectedSteps;minimumAverageSpeed=$profile[2];holdEveryCycles=$drag.HoldEveryCycles;holdDurationMs=$drag.HoldDurationMs;expectedPeakHolds=6};
                    capture=[ordered]@{bounds=$drag.CaptureBounds;width=$drag.Width;height=$drag.Height;stride=$drag.Stride;format='BGR24 top-down padded rows';method='BitBlt';masked=$false;guard=8;reusedNativeResources=$true;analysisAfterInput=$true};
                    input=[ordered]@{fullWindowDragging=$drag.FullWindowDragging;enteredBeforeMovement=$drag.EnteredBeforeMovement;startCursor=$drag.StartCursor;workArea=$drag.WorkArea;before=$drag.Before;after=$drag.After;
                        motionStartMs=$drag.MotionStartMs;motionEndMs=$drag.MotionEndMs;buttonUpMs=$drag.ButtonUpMs;motionPixels=$drag.MotionPixels;averageSpeedPxPerSecond=$averageSpeed;maxWidthChange=$maxWidthChange;maxHeightChange=$maxHeightChange;inputError=$drag.InputError;steps=@($drag.InputSteps);peakHolds=@($drag.PeakHolds)};
                    sampling=[ordered]@{frameCapacity=$drag.FrameCapacity;bufferExhausted=$drag.BufferExhausted;minimumPeriodMs=$drag.MinimumSamplePeriodMs;postReleaseMs=$drag.PostReleaseMs;postReleaseFrames=$postReleaseFrames.Count;frameCount=$frames.Count;durationMs=$drag.DurationMs;medianGapMs=$medianGap;maxGapMs=$maxGap;captureError=$drag.CaptureError};
                    pixels=[ordered]@{nearBlackMaxChannel=8;solidSquare=8;thinWidth=2;longSide=24;inset=1;extraArcInset=1;edgeBand=8;radiusPixels=$radius;baseline=(Convert-FastResizeFrame $drag.Baseline -1);
                        blackPatchFrames=$blackFrames;edgeBlackPatchFrames=$edgeBlackFrames;exposedBlackPatchFrames=$exposedBlackFrames;baselineExpandedBlackPatchFrames=$baselineExpandedBlackFrames;geometryRaceFrames=$raceFrames;stableGeometryFrames=($frames.Count-$raceFrames);exposedPixels=$exposedPixels;checkedPixels=$checkedPixels;baselineExpandedPixels=$baselineExpandedPixels;
                        motionFrames=$motionFrames.Count;motionStableFrames=$motionStable.Count;motionStableExposedPixels=$motionStableExposedPixels;motionStableExposureFrames=$motionStableExposureFrames;motionStableBaselineExpandedPixels=$motionStableBaselineExpandedPixels;motionStableBaselineExpandedFrames=$motionStableBaselineExpandedFrames;
                        movingFrames=$movingFrames.Count;holdFrames=$holdFrames.Count;holdOverlapFrames=$holdOverlapFrames.Count;outsideMotionFrames=$outsideMotionFrames.Count};
                    frames=$frames;messages=$drag.MessageDeltas;liveResizePaint=$drag.LiveResizePaint;
                    files=[ordered]@{archive=$archiveName;archiveSha256=(Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant();images=$images.ToArray()};
                    passed=($errors.Count -eq 0);errors=$errors.ToArray();
                    coverage='Real fast single-edge desktop resize on two bright default-theme configurations, with all 192 fast steps retained and six 120ms held-button peak observations included in average speed. Moving, peak-hold, overlapping and post-release frames are identified separately. Native unmasked fixed-ROI samples retain all pixels, including the 240ms observation after button release; no repaint is forced for capture. Bounds changes or WM_SIZE count changes mark geometry races, whose automatic gates cover only the baseline rounded interior. Stable-geometry samples cover the before/after rounded intersection; baseline-expanded coverage includes peak holds and does not claim the first exposure instant. Immediate previous-frame exposure remains diagnostic. Racing expansion bands, one-pixel lines, nonblack artifacts and intervals between samples remain outside the claim. Physical high DPI and cross-monitor movement are not tested.'}
                if ($null -ne $DiagnosticMode) {
                    $result['productTrace'] = [ordered]@{schemaVersion=1;clock='QPC';frequency=[long]$drag.TraceFrequency;clockOriginTick=[long]$drag.ClockOriginTick;
                        meaning='Read-only product layout/nonclient/client/position completion counters and QPC timestamps. Completion does not establish DWM presentation; interrupted or changed publications are retained without retry.'}
                    $result['resizeDiagnostic'] = [ordered]@{mode=[int]$DiagnosticMode;before=$diagnosticBefore;after=$diagnosticAfter;
                        applyDelta=($diagnosticAfter.applyCount-$diagnosticBefore.applyCount);baseNcResult=($diagnosticAfter.baseNcProperty-1);effectiveNcResult=($diagnosticAfter.effectiveNcProperty-1)}
                }
                if ($CornerBackdrop) {
                    $result['cornerBackdrop'] = [ordered]@{schemaVersion=1;metadata='backdrop.json';profile=$(if ($SlowProfile) {'slow'} else {'fast'});expectedRgb=@(96,160,208)}
                    $result.coverage = 'Supplemental slow/fast real single-edge resize over a separately owned nonblack backdrop. Existing interior gates remain; the separate corner analyzer checks raw full-capture corner/exterior/released regions against clean hidden-target references. Geometry races, paint/presentation delays, cursor pixels and sampling gaps remain explicit limitations. No desktop redraw is forced for capture.'
                }
                if ($CaptureTimingOnly) {
                    $result['captureTiming'] = [ordered]@{schemaVersion=1;clock='QPC';frequency=[long]$drag.TraceFrequency;clockOriginTick=[long]$drag.ClockOriginTick;
                        meaning='Timing-only capture of a separate native single-window control; no Ditto product trace is read.'}
                    $result.coverage = 'Independent native single-window control using the unchanged 192-step real mouse trajectory, six peak holds, speed, pixel and sampling gates. All raw frames and QPC capture intervals are retained. The control has no Ditto child windows, custom nonclient surfaces, database or clipboard behavior; observations cannot alone identify the desktop compositor or screen capture as the cause.'
                }
                if (!$result.passed) { $failures.Add("$($name): $($errors -join '; ')") }
                $result | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $folder "$name.json") -Encoding utf8
                $script:fastResizeCases.Add([ordered]@{name=$name;file="$name.json";passed=$result.passed})
                Write-Host "Fast desktop resize $name : $($frames.Count) frames, $([math]::Round($averageSpeed))px/s, $blackFrames black-patch frames, $raceFrames geometry races"
            } catch {
                $caseFailure = $_.Exception
                if ($CornerBackdrop -and $null -eq $backdrop) {
                    try { $backdrop = Get-CornerBackdropFailureSession $caseFailure }
                    catch { $cornerErrors.Add("startup-session: $($_.Exception.ToString())") }
                    if ($null -eq $backdrop) {
                        if (!$cornerHelperEntered) { $cornerCleanupSafe = $true }
                        else {
                            try {
                                $startAttempted = Get-CornerBackdropFailureStartAttempted $caseFailure
                                $cornerCleanupSafe = $startAttempted -is [bool] -and !$startAttempted
                            } catch { $cornerErrors.Add("startup-state: $($_.Exception.ToString())") }
                        }
                    }
                }
                $failures.Add("$($name): $($caseFailure.ToString())")
                $script:fastResizeCases.Add([ordered]@{name=$name;file="$name.json";passed=$false;failure=$caseFailure.ToString()})
                try { [ordered]@{schemaVersion=2;name=$name;configuration=$Configuration;passed=$false;errors=@($caseFailure.ToString())} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $folder "$name.json") -Encoding utf8 }
                catch { $failures.Add("$($name) save-case-failure: $($_.Exception.ToString())") }
            } finally {
                if ($CornerBackdrop) {
                    try {
                        if ($null -ne $backdropCase) { Complete-CornerBackdropCase $Window $folder $name $backdropCase }
                    } catch { $cornerErrors.Add("reference: $($_.Exception.ToString())") }
                    finally {
                        if ($null -ne $backdrop) {
                            try { $backdrop.Dispose() } catch { $cornerErrors.Add("dispose: $($_.Exception.ToString())") }
                            try {
                                $finalEvidence = $backdrop.SnapshotEvidence()
                                $cornerCleanupSafe = $finalEvidence.ThreadExited -and $finalEvidence.ThreadJoined -and
                                    ($finalEvidence.CreatedHandle -eq 0 -or $finalEvidence.WindowDestroyed) -and
                                    (!$finalEvidence.ClassRegistered -or $finalEvidence.ClassUnregistered) -and
                                    $finalEvidence.Handle -eq 0 -and $finalEvidence.Brush -eq 0 -and
                                    $finalEvidence.Disposed -and $finalEvidence.EventsDisposed -and
                                    $finalEvidence.RejectedErrors -eq 0
                                foreach ($field in 'Errors','CleanupErrors') { foreach ($failure in @($finalEvidence.$field)) { $cornerErrors.Add("$($field): $failure") } }
                                if (!$finalEvidence.Disposed -or !$finalEvidence.EventsDisposed -or $finalEvidence.Handle -ne 0 -or $finalEvidence.Brush -ne 0 -or $finalEvidence.RejectedErrors -ne 0) { $cornerErrors.Add('Corner backdrop resources or error evidence were not fully released') }
                                $finalEvidence | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath (Join-Path $folder "$name.backdrop-evidence.json") -Encoding utf8
                            } catch { $cornerErrors.Add("final-evidence: $($_.Exception.ToString())") }
                        }
                    }
                    if (!$cornerCleanupSafe) {
                        $script:resizeCornerCleanupBlocked = $true
                        $cornerErrors.Add('Corner backdrop cleanup is incomplete or unknown; subsequent cases are blocked')
                    }
                    foreach ($failure in $cornerErrors) { $failures.Add("$($name) corner-cleanup: $failure") }
                    if ($cornerErrors.Count -and $script:fastResizeCases.Count) {
                        $script:fastResizeCases[-1].passed = $false
                        try {
                            $casePath = Join-Path $folder "$name.json"
                            $failedCase = Get-Content -LiteralPath $casePath -Raw | ConvertFrom-Json
                            $failedCase.passed = $false
                            $failedCase.errors = @($failedCase.errors) + @($cornerErrors.ToArray())
                            $failedCase | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $casePath -Encoding utf8
                        } catch { $failures.Add("$($name) save-corner-failure: $($_.Exception.ToString())") }
                    }
                }
                $drag=$null
                [GC]::Collect()
                try { [ordered]@{stage='completed';name=$name;completedCases=$script:fastResizeCases.Count} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $folder 'progress.json') -Encoding utf8 }
                catch { $failures.Add("$($name) save-progress: $($_.Exception.ToString())") }
                try {
                    $fastSummary = [ordered]@{schemaVersion=2;cases=$script:fastResizeCases.ToArray();passed=($failures.Count -eq 0 -and @($script:fastResizeCases | Where-Object {!$_.passed}).Count -eq 0);errors=@($script:fastResizeCases | Where-Object {!$_.passed} | ForEach-Object {$_.name})}
                    if ($CornerBackdrop) { $fastSummary['failures'] = $failures.ToArray() }
                    $fastSummary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $folder 'summary.json') -Encoding utf8
                }
                catch { $failures.Add("$($name) save-summary: $($_.Exception.ToString())") }
            }
            if ($CornerBackdrop -and !$cornerCleanupSafe) { throw "Corner backdrop exit was not verified: $($failures -join '; ')" }
        }
    }
    if ($failures.Count) { throw "Fast desktop resize failures: $($failures -join '; ')" }
}



function Save-DesktopContactSheet($Drag, [string]$Name) {
    $lastFrame = $Drag.Frames.Length - 1
    $indices = @(0, [int]($lastFrame / 7), [int](2 * $lastFrame / 7),
        [int](3 * $lastFrame / 7), [int](4 * $lastFrame / 7),
        [int](5 * $lastFrame / 7), [int](6 * $lastFrame / 7), $lastFrame)
    $sheet = [Drawing.Bitmap]::new(4 * 192, 2 * 278, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($sheet)
    $font = [Drawing.Font]::new('Segoe UI', 8)
    try {
        $graphics.Clear([Drawing.Color]::White)
        for ($tile = 0; $tile -lt $indices.Length; ++$tile) {
            $frame = $Drag.Frames[$indices[$tile]]
            $image = [Drawing.Bitmap]::new(192, 256, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try {
                $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, 192, 256), [Drawing.Imaging.ImageLockMode]::WriteOnly, $image.PixelFormat)
                try { [Runtime.InteropServices.Marshal]::Copy($frame.WindowPixels, 0, $locked.Scan0, $frame.WindowPixels.Length) }
                finally { $image.UnlockBits($locked) }
                $x = ($tile % 4) * 192
                $y = [int][math]::Floor($tile / 4) * 278
                $graphics.DrawImageUnscaled($image, $x, $y)
                $graphics.DrawString("$($frame.ElapsedMs)ms  $($frame.WindowWidth)x$($frame.WindowHeight)  edges:$($frame.Edges)", $font, [Drawing.Brushes]::Black, $x, ($y + 256))
            } finally { $image.Dispose() }
        }
        $sheet.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $font.Dispose(); $graphics.Dispose(); $sheet.Dispose() }
}

function Test-DesktopResize([IntPtr]$Window, [IntPtr]$List, [string]$Name) {
    $dragWorkArea = [QuickPasteProbe]::GetDragWorkArea()
    $dragBounds = [QuickPasteProbe]::FitDragBounds($dragWorkArea)
    foreach ($target in @(@(10,'left'), @(11,'right'), @(12,'top'), @(15,'bottom'),
        @(13,'top-left'), @(14,'top-right'), @(16,'bottom-left'), @(17,'bottom-right'))) {
        if (-not [QuickPasteProbe]::MoveWindow($Window, $dragBounds.Left, $dragBounds.Top, ($dragBounds.Right - $dragBounds.Left), ($dragBounds.Bottom - $dragBounds.Top), $true)) { throw 'Cannot position the isolated desktop drag test' }
        Start-Sleep -Milliseconds 100
        $captureName = "desktop-drag-$Name-$($target[1])"
        try { $drag = [QuickPasteProbe]::DragResizeDesktop($Window, $List, $target[0]) }
        catch {
            $script:probeResults.Add([ordered]@{name=$captureName; direction=$target[1]; failure=$_.Exception.ToString()})
            throw
        }
        if ($drag.Frames.Length -gt 0) { Save-DesktopContactSheet $drag $captureName }
        $blankThreshold = [math]::Max(3, [int][math]::Floor($drag.Baseline.Edges / 12))
        $frames = @($drag.Frames | ForEach-Object { [ordered]@{elapsedMs=$_.ElapsedMs; width=$_.WindowWidth; height=$_.WindowHeight; edges=$_.Edges; windowEdges=$_.WindowEdges; nonClientEdges=$_.NonClientEdges; bottomEdges=$_.BottomEdges} })
        $gaps = @(for ($index = 1; $index -lt $frames.Count; ++$index) { $frames[$index].elapsedMs - $frames[$index - 1].elapsedMs })
        $sortedGaps = @($gaps | Sort-Object)
        $middle = [int][math]::Floor($sortedGaps.Count / 2)
        $medianGap = if ($sortedGaps.Count -eq 0) { 0 } elseif ($sortedGaps.Count % 2 -eq 0) { ($sortedGaps[$middle - 1] + $sortedGaps[$middle]) / 2 } else { $sortedGaps[$middle] }
        $blankFrames = @($frames | Where-Object { $_.edges -lt $blankThreshold }).Count
        $script:probeResults.Add([ordered]@{name=$captureName; direction=$target[1]; hitTest=$drag.HitTest;
            actualDpi=[QuickPasteProbe]::GetDpiForWindow($Window); input='SendInput mouse button and SetCursorPos movement';
            capture='Continuous desktop StretchBlt of the isolated window masked by its region, plus list interior; no PrintWindow or forced repaint';
            requestedSleepMs=8; actualMedianGapMs=$medianGap; actualMaxGapMs=$(if ($sortedGaps.Count) { $sortedGaps[-1] } else { 0 }); durationMs=$drag.DurationMs; frameCount=$frames.Count; baselineEdges=$drag.Baseline.Edges;
            blankThreshold=$blankThreshold; sampledBlankFrames=$blankFrames; baselineWindowEdges=$drag.Baseline.WindowEdges; baselineNonClientEdges=$drag.Baseline.NonClientEdges; baselineBottomEdges=$drag.Baseline.BottomEdges; maxWidthChange=$drag.MaxWidthChange; maxHeightChange=$drag.MaxHeightChange;
            messages=$drag.MessageDeltas; frames=$frames; contactSheet="$captureName.png";
            fullWindowDragging=$drag.FullWindowDragging; enteredBeforeMovement=$drag.EnteredBeforeMovement;
            mouseCycles=$drag.Cycles; mouseStepsPerCycle=$drag.StepsPerCycle; requestedMouseStepMs=$drag.StepDelayMs;
            startCursor=$drag.StartCursor; before=$drag.Before; after=$drag.After; dragWorkArea=$drag.DragWorkArea; requestedPointerMargin=104;
            inputSteps=$drag.InputSteps; inputError=$drag.InputError; captureError=$drag.CaptureError;
            coverage='3 cycles of 48 real mouse steps at 4px/20ms, each expanding 96px then returning with the button held. Whole-window contact sheets and NC/bottom edge activity accompany list blank checks. Samples cannot exclude sub-sample flashes or validate a physical display, high DPI, or another machine.'})
        if (!$drag.FullWindowDragging -or !$drag.EnteredBeforeMovement -or $drag.InputError -or $drag.CaptureError -or $drag.InputSteps.Length -ne 144) {
            throw "Real live-drag input or sampling failed for $captureName; inspect the retained input trace and errors"
        }
        if ($drag.Frames.Length -lt 20) { throw "Too few continuous desktop samples for $captureName ($($drag.Frames.Length)); actual timestamps and contact sheet were retained" }
        if ($drag.MessageDeltas['WM_ENTERSIZEMOVE'] -ne 1 -or $drag.MessageDeltas['WM_EXITSIZEMOVE'] -ne 1 -or $drag.MessageDeltas['WM_SIZE'] -lt 10) {
            throw "Real modal resize loop or expected diagnostic counters missing for $captureName"
        }
        $horizontal = $target[0] -in 10,11,13,14,16,17
        $vertical = $target[0] -in 12,15,13,14,16,17
        if (($horizontal -and $drag.MaxWidthChange -lt 48) -or ($vertical -and $drag.MaxHeightChange -lt 48)) {
            throw "Mouse drag did not change the expected dimensions for $captureName"
        }
        if ($blankFrames -gt 0) { throw "Captured $blankFrames nearly blank list frames during $captureName" }
        Write-Host "Verified $captureName ($($frames.Count) desktop samples, $($drag.MessageDeltas['WM_SIZE']) WM_SIZE, no sampled blank frames)"
    }
}

function Write-ColorProgress([string]$Stage, [string]$Failure = '', [object]$Details = $null) {
    Write-Host "Isolated color check: $Stage"
    if ($null -eq $script:colorProgress) { $script:colorProgress = [Collections.Generic.List[object]]::new() }
    $entry = [ordered]@{stage=$Stage; utc=[DateTime]::UtcNow.ToString('o')}
    if ($null -ne $Details) { $entry.details = $Details }
    $script:colorProgress.Add($entry)
    [ordered]@{completed=($Stage -eq 'completed'); lastStage=$Stage; error=$(if ($Failure) { $Failure } else { $null }); stages=@($script:colorProgress.ToArray())} |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath 'checks/colors-progress.json' -Encoding utf8
}

function Save-ColorProbeImage([IntPtr]$Window, [string]$Name) {
    # Read the disposable runner desktop without synchronous WM_PRINT/PrintWindow.
    # A modal or unresponsive control must not block retention of diagnostics.
    $sample = [QuickPasteProbe]::CaptureWindowColors($Window, $Window)
    $image = [Drawing.Bitmap]::new($sample.WindowWidth, $sample.WindowHeight, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, $image.Width, $image.Height), [Drawing.Imaging.ImageLockMode]::WriteOnly, $image.PixelFormat)
        try { [Runtime.InteropServices.Marshal]::Copy($sample.WindowNativePixels, 0, $locked.Scan0, $sample.WindowNativePixels.Length) }
        finally { $image.UnlockBits($locked) }
        $image.Save((Join-Path $PWD "checks/$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $image.Dispose() }
}

function Get-SearchFrameSnapshot([IntPtr]$Window) {
    $search = [QuickPasteProbe]::GetDlgItem($Window, 0x202)
    $focus = [QuickPasteProbe]::ReadGuiFocus($search)
    [QuickPasteProbe]::RequireWindow($Window, $focus.ProcessId, 'inspect search frame parent')
    [QuickPasteProbe]::RequireWindow($search, $focus.ProcessId, 'inspect search frame child')
    if ([QuickPasteProbe]::GetParent($search) -ne $Window) { throw 'Search frame is not a direct popup child' }
    return [ordered]@{popup=(Get-ColorControlState $Window); search=(Get-ColorControlState $search); focus=$focus;
        textLength=([QuickPasteProbe]::ReadTextBounded($search, 'inspect search frame text')).Length; actualDpi=[QuickPasteProbe]::GetDpiForWindow($search)}
}

function Test-SearchFramePixels($Sample, $Before, $After, [IntPtr]$Window, [IntPtr]$List, [string]$Stage) {
    $focused = $Stage -ne 'focused'
    $expectedTextLength = if ($Stage -eq 'search') { 7 } else { 0 }
    $expectedFocus = if ($focused) { $Before.search.handle } else { $List.ToInt64() }
    # The custom-colors fixture explicitly selects CTheme::Load's (Default) branch.
    # These expectations are independent of the list cache and desktop pixels.
    $background = 0xF0F0F0
    $borderColor = if ($focused) { 0x3C64D2 } else { $background }
    $bandColor = if ($focused) { 0xFFFFFF } else { $background }
    $dpi = $Before.actualDpi
    $border = [int][math]::Floor($dpi / 96.0 + 0.5)
    $outer = [QuickPasteProbe+Rect]::new()
    $outer.Left = $Before.search.rect.Left - $Before.popup.rect.Left
    $outer.Top = $Before.search.rect.Top - $Before.popup.rect.Top
    $outer.Right = $Before.search.rect.Right - $Before.popup.rect.Left
    $outer.Bottom = $Before.search.rect.Bottom - $Before.popup.rect.Top
    $client = [QuickPasteProbe+Rect]::new()
    $client.Left = $Before.search.clientOriginScreen.X - $Before.popup.rect.Left
    $client.Top = $Before.search.clientOriginScreen.Y - $Before.popup.rect.Top
    $client.Right = $client.Left + $Before.search.clientRect.Right
    $client.Bottom = $client.Top + $Before.search.clientRect.Bottom
    $pixels = [QuickPasteProbe]::MeasureSearchFramePixels($Sample.WindowNativePixels, $Sample.WindowStride, $Sample.WindowWidth, $Sample.WindowHeight, $outer, $client, $border, $borderColor, $bandColor)
    $areas = @($pixels.Sides) + @($pixels.Bands)
    $clipping = [QuickPasteProbe]::CheckSearchFrameClipping($Window, [IntPtr][long]$Before.search.handle, $Sample.WindowBounds, $Before.search.rect, $areas)
    $listBackground = [QuickPasteProbe]::SendMessageBounded($List, 0x1000, 0, 0, 'cross-check default theme list background').ToInt32()
    $consistent = ($Before | ConvertTo-Json -Depth 6 -Compress) -ceq ($After | ConvertTo-Json -Depth 6 -Compress)
    $errors = [Collections.Generic.List[string]]::new()
    if (!$consistent) { $errors.Add('Search geometry/focus changed during the desktop sample') }
    if (($Before.popup.rect | ConvertTo-Json -Compress) -cne ($Sample.WindowBounds | ConvertTo-Json -Compress)) { $errors.Add('Desktop capture bounds differ from the inspected popup') }
    if ($dpi -lt 96 -or $Before.search.class -ne 'Edit' -or !$Before.search.visible -or
        !$Before.search.clientRectSucceeded -or !$Before.search.clientOriginSucceeded) { $errors.Add('Invalid search window/client/DPI state') }
    if ($Before.focus.FocusWindow -ne $expectedFocus -or $Before.focus.ActiveWindow -ne $Window.ToInt64() -or $Before.textLength -ne $expectedTextLength) { $errors.Add('Unexpected actual GUI focus or search text length') }
    if ($Before.focus.ThreadId -ne $Before.search.threadId -or $Before.focus.ThreadId -ne $Before.popup.threadId -or
        $Before.focus.ProcessId -ne $Before.search.processId -or $Before.focus.ProcessId -ne $Before.popup.processId) { $errors.Add('GUI focus snapshot is not bound to the popup/search thread and process') }
    if ($listBackground -ne $background) { $errors.Add('List cache differs from the independent default-theme background') }
    if ($clipping.ParentRegionType -le 0 -or $clipping.SearchRegionType -le 0 -or $clipping.ClippedPixels -ne 0) { $errors.Add('Complete search frame/NC bands are not visible in the actual window regions') }
    $sampled = [int](($areas | Measure-Object -Property Area -Sum).Sum)
    $exact = [int](($areas | Measure-Object -Property ExactPixels -Sum).Sum)
    if ($sampled -le 0 -or $exact -ne $sampled -or $clipping.SampledPixels -ne $sampled) { $errors.Add('Search frame or nonclient-band pixels differ from the expected colors') }
    return [ordered]@{passed=($errors.Count -eq 0); error=($errors -join '; '); capture='Same actual desktop sample as colors stage';
        captureWidth=$Sample.WindowWidth; captureHeight=$Sample.WindowHeight; actualDpi=$dpi; borderPixels=$border;
        expectedFocused=$focused; expectedFocusWindow=$expectedFocus; expectedTextLength=$expectedTextLength;
        expectedBorderColorRef=$borderColor; expectedBandColorRef=$bandColor; theme='(Default)'; themeBackgroundColorRef=$background; listBackgroundColorRef=$listBackground;
        before=$Before; after=$After; snapshotConsistent=$consistent; rectInCapture=$outer; clientRectInCapture=$client;
        sides=@($pixels.Sides); bands=@($pixels.Bands); sampledPixels=$sampled; exactPixels=$exact; mismatchedPixels=($sampled-$exact);
        clippedPixels=$clipping.ClippedPixels; clipping=$clipping}
}


function Test-ColorStage([IntPtr]$Window, [IntPtr]$List, [string]$Stage, [string[]]$Roles) {
    Write-ColorProgress "capture-$Stage"
    Start-Sleep -Milliseconds 120
    $checkFrame = $Stage -in 'focused','inactive','search','scroll','scroll-hover'
    $frameBefore, $frameAfter, $frameError, $searchFrame = $null, $null, $null, $null
    if ($checkFrame) {
        try { $frameBefore = Get-SearchFrameSnapshot $Window }
        catch { $frameError = $_.Exception.ToString() }
    }
    $sample = [QuickPasteProbe]::CaptureWindowColors($Window, $List)
    if ($checkFrame) {
        try { $frameAfter = Get-SearchFrameSnapshot $Window }
        catch { $frameError = "$frameError; $($_.Exception)" }
    }
    $image = [Drawing.Bitmap]::new($sample.WindowWidth, $sample.WindowHeight, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $locked = $image.LockBits([Drawing.Rectangle]::new(0, 0, $image.Width, $image.Height), [Drawing.Imaging.ImageLockMode]::WriteOnly, $image.PixelFormat)
        try { [Runtime.InteropServices.Marshal]::Copy($sample.WindowNativePixels, 0, $locked.Scan0, $sample.WindowNativePixels.Length) }
        finally { $image.UnlockBits($locked) }
        $image.Save((Join-Path $PWD "checks/colors-$Stage.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $image.Dispose() }
    $counts = @()
    foreach ($role in $Roles) {
        $rgb = $script:uiColorRgb[$role]
        $color = [int]$rgb[0] -bor ([int]$rgb[1] -shl 8) -bor ([int]$rgb[2] -shl 16)
        $count = [QuickPasteProbe]::CountExactColor($sample.WindowNativePixels, $sample.WindowStride, $sample.WindowWidth, $sample.WindowHeight, $color)
        $counts += [ordered]@{role=$role; key="UiColor$role"; rgb=$rgb; colorRef=$color; exactPixels=$count}
    }
    $result = [ordered]@{name="colors-$Stage"; actualDpi=[QuickPasteProbe]::GetDpiForWindow($Window);
        capture='Actual desktop window pixels, masked by its window region'; configuredColors=16; colors=$counts}
    if ($checkFrame) {
        try {
            if ($frameError) { throw $frameError }
            $searchFrame = Test-SearchFramePixels $sample $frameBefore $frameAfter $Window $List $Stage
        } catch { $searchFrame = [ordered]@{passed=$false; error=$_.Exception.ToString(); before=$frameBefore; after=$frameAfter} }
        $result.searchFrame = $searchFrame
        Write-ColorProgress "$Stage-search-frame" '' $searchFrame
    }
    $script:probeResults.Add($result)
    if ($checkFrame) { Save-ProbeCheckpoint }
    foreach ($colorResult in $counts) {
        if ($colorResult.exactPixels -lt 3) { throw "Custom color $($colorResult.role) missing in $Stage desktop capture ($($colorResult.exactPixels) exact pixels)" }
    }
    if ($checkFrame -and !$searchFrame.passed) { throw "Complete search frame failed in $Stage desktop capture: $($searchFrame.error)" }
}

function Wait-ColorListCount([IntPtr]$Window, [IntPtr]$List, [string]$Query, [int]$Expected, [string]$Stage) {
    $limit = [DateTime]::UtcNow.AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 100
        $actual = [QuickPasteProbe]::SendMessageBounded($List, 0x1004, 0, 0, 'read synthetic color search count').ToInt32()
        if ($actual -eq $Expected) {
            Write-ColorProgress "$Stage-ready" '' ([ordered]@{query=$Query; expectedCount=$Expected; actualCount=$actual})
            return
        }
    } while ([DateTime]::UtcNow -lt $limit)
    Write-ColorProgress "$Stage-timeout" '' ([ordered]@{query=$Query; expectedCount=$Expected; actualCount=$actual})
    try { Save-ColorProbeImage $Window "colors-$Stage-timeout" }
    catch { Write-Warning "Could not retain the isolated search timeout screenshot: $($_.Exception.Message)" }
    throw "Custom-color search '$Query' expected $Expected rows but observed $actual after 8 seconds"
}

function Get-ColorEditorState([int]$ProcessId, [IntPtr]$Grid = [IntPtr]::Zero) {
    $windows = @([QuickPasteProbe]::ProcessWindows($ProcessId) | ForEach-Object {
        [ordered]@{handle=$_.ToInt64(); class=[QuickPasteProbe]::WindowClass($_); title=(Get-ProbeText $_)}
    })
    $children = @(for ($child = [QuickPasteProbe]::GetWindow($Grid, 5); $Grid -ne [IntPtr]::Zero -and $child -ne [IntPtr]::Zero; $child = [QuickPasteProbe]::GetWindow($child, 2)) {
        [ordered]@{handle=$child.ToInt64(); class=[QuickPasteProbe]::WindowClass($child); id=[QuickPasteProbe]::GetDlgCtrlID($child); visible=[QuickPasteProbe]::IsWindowVisible($child)}
    })
    return [ordered]@{windows=$windows; grid=$Grid.ToInt64(); children=$children}
}

function Get-ColorControlState([IntPtr]$Window) {
    [uint32]$processId = 0
    $threadId = [QuickPasteProbe]::GetWindowThreadProcessId($Window, [ref]$processId)
    $client = [QuickPasteProbe+Rect]::new()
    $hasClient = [QuickPasteProbe]::GetClientRect($Window, [ref]$client)
    $origin = [QuickPasteProbe+Point]::new()
    $hasOrigin = [QuickPasteProbe]::ClientToScreen($Window, [ref]$origin)
    return [ordered]@{handle=$Window.ToInt64(); id=[QuickPasteProbe]::GetDlgCtrlID($Window); threadId=$threadId; processId=$processId;
        class=[QuickPasteProbe]::WindowClass($Window); visible=[QuickPasteProbe]::IsWindowVisible($Window);
        rect=(Get-ProbeRect $Window); clientRect=$client; clientRectSucceeded=$hasClient;
        clientOriginScreen=$origin; clientOriginSucceeded=$hasOrigin}
}

function Get-ColorScrollDiscovery([IntPtr]$Window, [IntPtr]$List, [bool]$MoveSucceeded) {
    $popup = Get-ColorControlState $Window
    $listState = Get-ColorControlState $List
    $dpi = [QuickPasteProbe]::GetDpiForWindow($Window)
    $vertical = [QuickPasteProbe]::ReadScrollInfo($List, 1)
    $overflow = $vertical.Succeeded -and $vertical.Info.Maximum -gt 0 -and $vertical.Info.Page -gt 0 -and
        $vertical.Info.Page -le $vertical.Info.Maximum
    $expected = [ordered]@{top=$listState.rect.Top;
        right=[math]::Min(($popup.clientOriginScreen.X + $popup.clientRect.Right), $listState.rect.Right);
        bottom=$popup.clientOriginScreen.Y + $popup.clientRect.Bottom - [int][math]::Floor(33 * $dpi / 96 + 0.5);
        widths=@(8, 12 | ForEach-Object { [int][math]::Floor($_ * $dpi / 96 + 0.5) })}
    $children = @(for ($child = [QuickPasteProbe]::GetWindow($Window, 5); $child -ne [IntPtr]::Zero; $child = [QuickPasteProbe]::GetWindow($child, 2)) {
        Get-ColorControlState $child
    })
    # CWnd::PreCreateWindow replaces a null child ID with the CWnd pointer.
    # Identify the overlay by its MFC class, exact layout and real scroll range.
    $candidates = @($children | Where-Object { $overflow -and $_.visible -and $_.class -like 'Afx:*' -and
        $_.rect.Top -eq $expected.top -and $_.rect.Right -eq $expected.right -and $_.rect.Bottom -eq $expected.bottom -and
        ($_.rect.Bottom - $_.rect.Top) -gt 4 * ($_.rect.Right - $_.rect.Left) -and
        $expected.widths -contains ($_.rect.Right - $_.rect.Left) })
    return [ordered]@{moveSucceeded=$MoveSucceeded; requestedRect=[ordered]@{left=10; top=10; width=340; height=270};
        popup=$popup; list=$listState; actualDpi=$dpi; expectedVerticalRect=$expected; verticalOverflow=$overflow;
        itemCount=[QuickPasteProbe]::SendMessageBounded($List, 0x1004, 0, 0, 'read color scrollbar item count').ToInt32();
        countPerPage=[QuickPasteProbe]::SendMessageBounded($List, 0x1028, 0, 0, 'read color scrollbar page count').ToInt32();
        vertical=$vertical; horizontal=[QuickPasteProbe]::ReadScrollInfo($List, 0);
        candidateCount=$candidates.Count; candidateHandles=@($candidates | ForEach-Object { $_.handle }); children=$children}
}

function Test-ColorOverrides([IntPtr]$Window, [IntPtr]$List, [string]$Settings) {
    if ((Get-Content -LiteralPath $Settings -Raw) -notmatch '(?m)^Theme2=\(Default\)\r?$') { throw 'Expected the explicit default-theme color fixture' }
    # Select the first synthetic clip and focus the list through its own mouse handler.
    Write-ColorProgress 'select-list'
    [QuickPasteProbe]::PostClick($List, 100, 10)
    Test-ColorStage $Window $List 'focused' @('ClipPasted','SelectedBG','SelectedText','IndexDivider','StarIcon','StickyIcon','ShortcutIcon','GroupIcon','InGroupIcon')
    $search = [QuickPasteProbe]::GetDlgItem($Window, 0x202)
    Write-ColorProgress 'focus-search'
    [QuickPasteProbe]::PostClick($search, 30, 10)
    Test-ColorStage $Window $List 'inactive' @('InactiveSelectedBG','InactiveSelectedText','SearchFocusBorder')
    # Nonempty FillList searches include nested groups. "notes" also matches
    # the synthetic "Design notes" group, so use the unique clip word instead.
    $query = 'Project'
    Write-ColorProgress 'search-project'
    [QuickPasteProbe]::SendTextBounded($search, $query, 'set synthetic color search')
    Wait-ColorListCount $Window $List $query 1 'search-project'
    Test-ColorStage $Window $List 'search' @('SearchMatch','SearchFocusBorder')
    Write-ColorProgress 'clear-search'
    [QuickPasteProbe]::SendTextBounded($search, '', 'clear synthetic color search')
    Wait-ColorListCount $Window $List '' 12 'clear-search'
    $moveSucceeded = [QuickPasteProbe]::MoveWindow($Window, 10, 10, 340, 270, $true)
    Start-Sleep -Milliseconds 200
    $discovery = Get-ColorScrollDiscovery $Window $List $moveSucceeded
    Write-ColorProgress 'scrollbar-discovery' '' $discovery
    if (!$moveSucceeded -or $discovery.candidateCount -ne 1) {
        try { Save-ColorProbeImage $Window 'colors-scrollbar-discovery-failed' }
        catch { Write-Warning "Could not retain the isolated scrollbar discovery screenshot: $($_.Exception.Message)" }
        throw "Expected one isolated custom-color vertical modern scroll bar; MoveWindow=$moveSucceeded, candidates=$($discovery.candidateCount), items=$($discovery.itemCount), page=$($discovery.countPerPage). See colors-progress.json and colors-scrollbar-discovery-failed.png"
    }
    $bars = @($discovery.candidateHandles | ForEach-Object { [IntPtr][long]$_ })
    $savedCursor = [QuickPasteProbe]::ReadCursor()
    try {
        # The scrollbar uses TrackMouseEvent. Drive actual enter/leave so its
        # hover state agrees with the desktop cursor throughout pixel sampling.
        $normalPointer = [QuickPasteProbe]::MoveCursorToWindow($List)
        Write-ColorProgress 'scroll-normal' '' $normalPointer
        Test-ColorStage $Window $List 'scroll' @('ScrollThumb','ScrollTrack')
        $hoverPointer = [QuickPasteProbe]::MoveCursorToWindow($bars[0])
        Write-ColorProgress 'scroll-hover' '' $hoverPointer
        Test-ColorStage $Window $List 'scroll-hover' @('ScrollThumbHover','ScrollTrack')
    } finally {
        [QuickPasteProbe]::RestoreCursor($savedCursor)
    }
    $text = Get-Content -LiteralPath $Settings -Raw
    foreach ($role in $script:uiColorRgb.Keys) {
        $rgb = $script:uiColorRgb[$role]
        $color = [int]$rgb[0] -bor ([int]$rgb[1] -shl 8) -bor ([int]$rgb[2] -shl 16)
        if ($text -notmatch "(?m)^UiColor$role=$color\r?$") { throw "Isolated color setting UiColor$role was not preserved" }
    }
}

function Save-ColorFailureImage([IntPtr[]]$Windows, [int]$ProcessId, [string]$Name) {
    foreach ($window in $Windows) {
        if ($window -eq [IntPtr]::Zero -or -not [QuickPasteProbe]::IsWindow($window) -or -not [QuickPasteProbe]::IsWindowVisible($window)) { continue }
        try {
            [QuickPasteProbe]::RequireWindow($window, $ProcessId, 'retain isolated editor failure screenshot')
            Save-ColorProbeImage $window $Name
            return
        }
        catch { Write-Warning "Could not retain native editor diagnostics for HWND $($window): $($_.Exception.Message)" }
    }
}

function Get-ColorSetting([string]$Settings, [string]$Role) {
    $matches = [regex]::Matches((Get-Content -LiteralPath $Settings -Raw), "(?m)^UiColor$Role=(-?\d+)\r?$")
    if ($matches.Count -ne 1) { throw "Expected one isolated UiColor$Role setting, found $($matches.Count)" }
    $value = [int]$matches[0].Groups[1].Value
    if ($value -lt 0 -or $value -gt 0xFFFFFF) { throw "Expected a custom color for isolated UiColor$Role, observed $value" }
    return $value
}

function Wait-ColorWindowClosed([IntPtr]$Window, [int]$ProcessId, [string]$Operation) {
    $limit = [DateTime]::UtcNow.AddSeconds(5)
    while ([QuickPasteProbe]::IsWindow($Window) -and [QuickPasteProbe]::IsWindowVisible($Window)) {
        [QuickPasteProbe]::RequireWindow($Window, $ProcessId, $Operation)
        Start-Sleep -Milliseconds 80
        if ([DateTime]::UtcNow -gt $limit) { throw "Isolated window did not close during $Operation" }
    }
}

function Edit-ProbePastedColor([IntPtr]$Popup, [int]$ProcessId, [string]$Hex, [bool]$Save, [int]$ExpectedColor) {
    if ($Hex -notmatch '^[0-9A-F]{6}$') { throw 'Expected six uppercase RRGGBB digits for the native marker editor' }
    $stage = if ($Save) { 'commit' } else { 'cancel' }
    $dialog, $options, $grid = [IntPtr]::Zero, [IntPtr]::Zero, [IntPtr]::Zero
    $primaryFailure = $null
    try {
        Write-ColorProgress "editor-$stage-open-options"
        [QuickPasteProbe]::PostChecked($Popup, $ProcessId, 0x111, 32805, 0, 'open isolated Options')
        $limit = [DateTime]::UtcNow.AddSeconds(10)
        $advancedButton = [IntPtr]::Zero
        do {
            Start-Sleep -Milliseconds 80
            $found = @(foreach ($window in [QuickPasteProbe]::ProcessWindows($ProcessId)) {
                $button = [QuickPasteProbe]::FindVisibleControl($window, 2124)
                if ($button -ne [IntPtr]::Zero) { [ordered]@{window=$window; button=$button} }
            })
            if ($found.Count -gt 1) { throw 'Multiple isolated Options dialogs expose the Advanced button' }
            if ($found.Count -eq 1) { $options=$found[0].window; $advancedButton=$found[0].button }
            if ([DateTime]::UtcNow -gt $limit) { throw 'Options did not open for the marker color editor test' }
        } until ($advancedButton -ne [IntPtr]::Zero)
        Write-ColorProgress "editor-$stage-open-advanced"
        [QuickPasteProbe]::PostChecked($advancedButton, $ProcessId, 0xF5, 0, 0, 'click isolated Advanced button')
        $limit = [DateTime]::UtcNow.AddSeconds(10)
        do {
            Start-Sleep -Milliseconds 80
            $dialogs = @([QuickPasteProbe]::ProcessWindows($ProcessId) | Where-Object {
                [QuickPasteProbe]::GetDlgItem($_, 2121) -ne [IntPtr]::Zero -and [QuickPasteProbe]::GetDlgItem($_, 5001) -ne [IntPtr]::Zero
            })
            if ($dialogs.Count -gt 1) { throw 'Multiple isolated Advanced dialogs expose the native grid' }
            if ($dialogs.Count -eq 1) { $dialog=$dialogs[0] }
            if ([DateTime]::UtcNow -gt $limit) { throw 'Advanced options did not open for the marker color editor test' }
        } until ($dialog -ne [IntPtr]::Zero)
        $filter = [QuickPasteProbe]::GetDlgItem($dialog, 5001)
        $grid = [QuickPasteProbe]::GetDlgItem($dialog, 2121)
        [QuickPasteProbe]::RequireWindow($filter, $ProcessId, 'locate native marker search')
        Write-ColorProgress "editor-$stage-filter"
        # Search retains the English name in every language and selects/scrolls the match.
        [QuickPasteProbe]::SendTextBounded($filter, 'Pasted indicator', 'find the native marker color property')
        Start-Sleep -Milliseconds 150
        # The fixture assigns this property a unique RGB value. Find its real visible
        # swatch, then click the adjacent value text through MFC's mouse handler.
        $target = [QuickPasteProbe]::OpenColorValue($dialog, $grid, $ProcessId, $ExpectedColor)
        Write-ColorProgress "editor-$stage-value-click" '' $target
        $limit = [DateTime]::UtcNow.AddSeconds(3)
        do {
            [QuickPasteProbe]::RequireWindow($dialog, $ProcessId, 'wait for native marker Edit')
            [QuickPasteProbe]::RequireWindow($grid, $ProcessId, 'wait for native marker grid')
            $edit = [QuickPasteProbe]::UniqueVisibleEdit($grid, $ProcessId)
            if ($edit -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 80
            if ([DateTime]::UtcNow -gt $limit) { throw 'Clicking the exact marker value cell did not expose a native Edit' }
        } while ($true)
        if (-not [QuickPasteProbe]::IsChild($grid, $edit)) { throw 'Native color Edit is not owned by its property grid' }
        $editRect = Get-ProbeRect $edit
        $dialogRect = Get-ProbeRect $dialog
        $targetY = $dialogRect.Top + [int](($target.Swatch.Top + $target.Swatch.Bottom) / 2)
        if ($targetY -lt $editRect.Top -or $targetY -ge $editRect.Bottom) { throw 'Native color Edit does not cover the identified marker value row' }
        $beforeText = [QuickPasteProbe]::ReadTextBounded($edit, 'read original native marker color')
        $expectedHex = '{0:X2}{1:X2}{2:X2}' -f ($ExpectedColor -band 255), (($ExpectedColor -shr 8) -band 255), (($ExpectedColor -shr 16) -band 255)
        if ($beforeText.Trim().ToUpperInvariant() -ne $expectedHex) { throw "Native marker Edit initially contained '$beforeText', expected '$expectedHex'" }
        [QuickPasteProbe]::SendTextBounded($edit, $Hex, 'enter native marker color hex')
        [QuickPasteProbe]::RequireWindow($dialog, $ProcessId, 'verify live marker dialog after typing')
        [QuickPasteProbe]::RequireWindow($edit, $ProcessId, 'verify live marker Edit after typing')
        $readBack = [QuickPasteProbe]::ReadTextBounded($edit, 'read back native marker color hex')
        if ($readBack -cne $Hex) { throw "Native marker Edit read back '$readBack', expected '$Hex'" }
        Write-ColorProgress "editor-$stage-hex-entered" '' ([ordered]@{processId=$ProcessId; dialog=$dialog.ToInt64(); grid=$grid.ToInt64();
            edit=$edit.ToInt64(); class=[QuickPasteProbe]::WindowClass($edit);
            inputHex=$Hex; originalHex=$beforeText; readBackHex=$readBack; textLength=$readBack.Length; target=$target})
        Save-ColorProbeImage $dialog "colors-edit-$stage"
        Write-ColorProgress "editor-$stage-close"
        # OK reaches EndEditItem -> the native hex parser -> ordinary persistence.
        [QuickPasteProbe]::PostChecked($dialog, $ProcessId, 0x111, $(if ($Save) { 1 } else { 2 }), 0, "close native color editor with $stage")
        Wait-ColorWindowClosed $dialog $ProcessId "native color $stage"
    } catch {
        $primaryFailure = $_
        try { Write-ColorProgress "editor-$stage-failed" $primaryFailure.Exception.ToString() (Get-ColorEditorState $ProcessId $grid) }
        catch { Write-Warning "Could not retain native editor state: $($_.Exception.Message)" }
        Save-ColorFailureImage @($dialog, $options, $Popup) $ProcessId "colors-edit-$stage-failed"
        throw $primaryFailure
    } finally {
        try {
            if ([QuickPasteProbe]::IsWindow($dialog) -and [QuickPasteProbe]::IsWindowVisible($dialog)) {
                [QuickPasteProbe]::PostChecked($dialog, $ProcessId, 0x111, 2, 0, 'cancel native editor during cleanup')
                Wait-ColorWindowClosed $dialog $ProcessId 'native editor cleanup'
            }
            if ([QuickPasteProbe]::IsWindow($options) -and [QuickPasteProbe]::IsWindowVisible($options)) {
                [QuickPasteProbe]::PostChecked($options, $ProcessId, 0x10, 0, 0, 'close isolated Options')
                Wait-ColorWindowClosed $options $ProcessId 'isolated Options cleanup'
            }
        } catch {
            if ($null -eq $primaryFailure) { throw }
            Write-Warning "Native editor cleanup also failed: $($_.Exception.Message)"
        }
    }
}

function Test-ColorEditing([IntPtr]$Popup, [IntPtr]$List, [int]$ProcessId, [string]$Settings, [string]$Exe, [string]$Directory) {
    Write-ColorProgress 'editing-cancel-and-save'
    $before = Get-ColorSetting $Settings 'ClipPasted'
    $fixture = $script:uiColorRgb['ClipPasted']
    $fixtureColor = [int]$fixture[0] -bor ([int]$fixture[1] -shl 8) -bor ([int]$fixture[2] -shl 16)
    if ($before -ne $fixtureColor) { throw "The isolated native editor fixture color changed: $before, expected $fixtureColor" }
    Edit-ProbePastedColor $Popup $ProcessId '1A5BCD' $false $before
    $cancelled = Get-ColorSetting $Settings 'ClipPasted'
    if ($cancelled -ne $before) { throw 'Cancel persisted a marker color edit' }
    Invoke-ProbeCommand $Exe '/Open' $Directory
    [QuickPasteProbe]::ActivateChecked($Popup, $ProcessId)
    Edit-ProbePastedColor $Popup $ProcessId '1A5BCD' $true $before
    $saved = Get-ColorSetting $Settings 'ClipPasted'
    $expected = 0xCD5B1A # COLORREF stores R in the low byte, unlike the editor's RRGGBB text.
    $script:probeResults.Add([ordered]@{name='colors-editing'; inputHex='1A5BCD'; expectedColorRef=$expected;
        previousColorRef=$before; cancelledColorRef=$cancelled; savedColorRef=$saved;
        nativeEditor=$true; cancelPreserved=($cancelled -eq $before); parserAndSaveMatched=($saved -eq $expected)})
    if ($saved -ne $expected) { throw "Native color parser/save returned $saved for RRGGBB 1A5BCD; expected COLORREF $expected" }
    $script:uiColorRgb['ClipPasted'] = @(26,91,205)
    Invoke-ProbeCommand $Exe '/Open' $Directory
    [QuickPasteProbe]::ActivateChecked($Popup, $ProcessId)
    Test-ColorStage $Popup $List 'saved' @('ClipPasted')
}

function Test-LiveThemeReload([IntPtr]$Popup, [IntPtr]$List, [int]$ProcessId, [string]$Exe, [string]$Directory) {
    $themePath = Join-Path $Directory 'Themes/Selenized Dark.xml'
    $original = [IO.File]::ReadAllBytes($themePath)
    $originalWrite = [IO.File]::GetLastWriteTimeUtc($themePath)
    if ((Get-Content -LiteralPath (Join-Path $Directory 'Ditto.Settings') -Raw) -match '(?m)^UiColor') {
        throw 'Live theme reload must run without custom marker overrides'
    }
    $before = [QuickPasteProbe]::SendMessage($List, 0x1000, 0, 0).ToInt32() # LVM_GETBKCOLOR
    $colors = [ordered]@{MainWindowBG=0x53391F; ScrollBarThumb=0x6E14AA; ScrollBarThumbHover=0xAAA014; ScrollBarTrack=0x146E82}
    $savedCursor = [QuickPasteProbe]::ReadCursor()
    try {
        Invoke-ProbeCommand $Exe '/Close' $Directory
        Wait-ColorWindowClosed $Popup $ProcessId 'hide before live theme reload'
        [xml]$theme = [Text.Encoding]::UTF8.GetString($original)
        foreach ($key in $colors.Keys) {
            $node = $theme.DocumentElement.SelectSingleNode($key)
            if ($null -eq $node) { $node = $theme.CreateElement($key); [void]$theme.DocumentElement.AppendChild($node) }
            $color = $colors[$key]
            $node.InnerText = 'RGB({0},{1},{2})' -f ($color -band 255), (($color -shr 8) -band 255), (($color -shr 16) -band 255)
        }
        [IO.File]::WriteAllText($themePath, $theme.OuterXml, [Text.UTF8Encoding]::new($false))
        [IO.File]::SetLastWriteTimeUtc($themePath, $originalWrite.AddSeconds(2))
        $updatedWrite = [IO.File]::GetLastWriteTimeUtc($themePath)
        if ($updatedWrite -eq $originalWrite) { throw 'Isolated theme timestamp did not change' }
        Invoke-ProbeCommand $Exe '/Open' $Directory
        [QuickPasteProbe]::ActivateChecked($Popup, $ProcessId)
        $after = [QuickPasteProbe]::SendMessage($List, 0x1000, 0, 0).ToInt32()
        if ($after -ne $colors.MainWindowBG -or $after -eq $before) { throw "Theme reload retained the list background: before=$before, after=$after" }
        # Zero results hide the ListView behind a separate status control. Keep
        # real rows and expose unused ListView area below them instead.
        if (-not [QuickPasteProbe]::MoveWindow($Popup, 10, 10, 420, 600, $true)) { throw 'Cannot expose unused themed list area' }
        Start-Sleep -Milliseconds 150
        $itemCount = [QuickPasteProbe]::SendMessage($List, 0x1004, 0, 0).ToInt32()
        $countPerPage = [QuickPasteProbe]::SendMessage($List, 0x1028, 0, 0).ToInt32()
        $listVisible = [QuickPasteProbe]::IsWindowVisible($List)
        if (-not $listVisible -or $itemCount -ne 11 -or $countPerPage -lt $itemCount + 2) { throw 'The live themed ListView has no verified unused visible area' }
        $popupState = Get-ColorControlState $Popup
        $listState = Get-ColorControlState $List
        foreach ($state in $popupState, $listState) {
            if (-not $state.visible -or -not $state.clientRectSucceeded -or -not $state.clientOriginSucceeded) { throw 'Cannot verify visible themed list client coordinates' }
        }
        $scale = [QuickPasteProbe]::GetDpiForWindow($Popup) / 96.0
        $visibleLeft = [math]::Max($listState.clientOriginScreen.X, $popupState.clientOriginScreen.X)
        $visibleRight = [math]::Min(($listState.clientOriginScreen.X + $listState.clientRect.Right), ($popupState.clientOriginScreen.X + $popupState.clientRect.Right))
        $visibleBottom = [math]::Min(($listState.clientOriginScreen.Y + $listState.clientRect.Bottom), ($popupState.clientOriginScreen.Y + $popupState.clientRect.Bottom - [int][math]::Floor(33 * $scale + 0.5)))
        $sampleRect = [QuickPasteProbe+Rect]::new()
        $sampleRect.Left = $visibleLeft + [int][math]::Floor(24 * $scale + 0.5) - $popupState.rect.Left
        $sampleRect.Right = $visibleRight - [int][math]::Floor(24 * $scale + 0.5) - $popupState.rect.Left
        # Stay above the horizontal scrollbar, and inside the two spare rows.
        $sampleRect.Top = $visibleBottom - [int][math]::Floor(24 * $scale + 0.5) - $popupState.rect.Top
        $sampleRect.Bottom = $visibleBottom - [int][math]::Floor(16 * $scale + 0.5) - $popupState.rect.Top
        $backgroundSampleArea = ($sampleRect.Right - $sampleRect.Left) * ($sampleRect.Bottom - $sampleRect.Top)
        $minimumBackgroundPixels = [int][math]::Ceiling($backgroundSampleArea * 0.9)
        $unused = [QuickPasteProbe]::CaptureWindowColors($Popup, $List)
        $backgroundPixels = [QuickPasteProbe]::CountExactColorRect($unused.WindowNativePixels, $unused.WindowStride, $unused.WindowWidth, $unused.WindowHeight, $sampleRect, $colors.MainWindowBG)
        if ($minimumBackgroundPixels -lt 1000 -or $backgroundPixels -lt $minimumBackgroundPixels) { throw 'Reloaded theme did not paint unused visible ListView pixels' }
        $moved = [QuickPasteProbe]::MoveWindow($Popup, 10, 10, 340, 270, $true)
        Start-Sleep -Milliseconds 150
        $discovery = Get-ColorScrollDiscovery $Popup $List $moved
        if (-not $moved -or $discovery.candidateCount -ne 1) { throw 'Expected one live themed modern scrollbar' }
        $normalPointer = [QuickPasteProbe]::MoveCursorToWindow($List)
        $normal = [QuickPasteProbe]::CaptureWindowColors($Popup, $List)
        $normalThumb = [QuickPasteProbe]::CountExactColor($normal.WindowNativePixels, $normal.WindowStride, $normal.WindowWidth, $normal.WindowHeight, $colors.ScrollBarThumb)
        $normalTrack = [QuickPasteProbe]::CountExactColor($normal.WindowNativePixels, $normal.WindowStride, $normal.WindowWidth, $normal.WindowHeight, $colors.ScrollBarTrack)
        $hoverPointer = [QuickPasteProbe]::MoveCursorToWindow([IntPtr][long]$discovery.candidateHandles[0])
        $hover = [QuickPasteProbe]::CaptureWindowColors($Popup, $List)
        $hoverThumb = [QuickPasteProbe]::CountExactColor($hover.WindowNativePixels, $hover.WindowStride, $hover.WindowWidth, $hover.WindowHeight, $colors.ScrollBarThumbHover)
        $hoverTrack = [QuickPasteProbe]::CountExactColor($hover.WindowNativePixels, $hover.WindowStride, $hover.WindowWidth, $hover.WindowHeight, $colors.ScrollBarTrack)
        if ($normalThumb -lt 12 -or $normalTrack -lt 12 -or $hoverThumb -lt 12 -or $hoverTrack -lt 12) { throw 'Theme reload retained stale normal or hover scrollbar colors' }
        Save-ColorProbeImage $Popup 'theme-live-reload'
        $script:probeResults.Add([ordered]@{name='theme-live-reload'; processId=$ProcessId; popup=$Popup.ToInt64(); list=$List.ToInt64();
            noOverrides=$true; theme='Selenized Dark'; beforeWriteUtc=$originalWrite; afterWriteUtc=$updatedWrite;
            beforeBackground=$before; afterBackground=$after; expected=$colors; backgroundPixels=$backgroundPixels; minimumBackgroundPixels=$minimumBackgroundPixels;
            listVisible=$listVisible; itemCount=$itemCount; countPerPage=$countPerPage; backgroundSampleRect=$sampleRect; backgroundSampleArea=$backgroundSampleArea;
            backgroundPopup=$popupState; backgroundList=$listState; backgroundCaptureWidth=$unused.WindowWidth; backgroundCaptureHeight=$unused.WindowHeight; actualDpi=[QuickPasteProbe]::GetDpiForWindow($Popup);
            normalThumbPixels=$normalThumb; normalTrackPixels=$normalTrack; hoverThumbPixels=$hoverThumb; hoverTrackPixels=$hoverTrack;
            normalPointer=$normalPointer; hoverPointer=$hoverPointer; discovery=$discovery})
    } finally {
        [IO.File]::WriteAllBytes($themePath, $original)
        [IO.File]::SetLastWriteTimeUtc($themePath, $originalWrite)
        [QuickPasteProbe]::RestoreCursor($savedCursor)
    }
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
        [QuickPasteProbe]::PostClick($tree, $x, $y)
        $limit = [DateTime]::UtcNow.AddSeconds(2)
        do {
            # A synchronous query can run before the queued click; wait for the
            # actual native expansion while the matching button-up is queued.
            $expanded = ([QuickPasteProbe]::SendMessage($tree, 0x1127, $project, 0x20).ToInt32() -band 0x20) -ne 0
            if ($expanded) { break }
            if ([DateTime]::UtcNow -gt $limit) { throw 'Group chevron click did not expand' }
            Start-Sleep -Milliseconds 40
        } while ($true)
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

function Invoke-ProbeCommand([string]$Exe, [string]$Argument, [string]$Directory) {
    $command = Start-Process $Exe -ArgumentList $Argument -WorkingDirectory $Directory -WindowStyle Hidden -PassThru
    $commandFailure = $null
    try {
        if (!$command.WaitForExit(10000)) { throw "Isolated Ditto command $Argument did not return within 10 seconds" }
        if ($command.ExitCode -ne 0) { throw "Isolated Ditto command $Argument exited with $($command.ExitCode)" }
    } catch {
        $commandFailure = $_
        throw
    } finally {
        $cleanupErrors = [Collections.Generic.List[Exception]]::new()
        try {
            if (!$command.HasExited) { $command.Kill(); [void]$command.WaitForExit(5000) }
        } catch { $cleanupErrors.Add($_.Exception) }
        finally {
            try { $command.Dispose() } catch { $cleanupErrors.Add($_.Exception) }
        }
        if ($cleanupErrors.Count) {
            if ($null -ne $commandFailure) { $cleanupErrors.Insert(0,$commandFailure.Exception) }
            throw [AggregateException]::new('Isolated command failed during cleanup', $cleanupErrors.ToArray())
        }
    }
}

function Test-QuickPaste([string]$Name, [int]$Radius, [string[]]$Options, [bool]$PreviewOnly = $false, [hashtable]$PreviewSpec = $null, [hashtable]$ResizeDiagnostic = $null) {
    if ($null -ne $ResizeDiagnostic -and ($ResizeDiagnostic.mode -isnot [int] -or $ResizeDiagnostic.mode -notin 0..6 -or !$ResizeDiagnostic.outputDirectory)) { throw 'Invalid isolated resize diagnostic options' }
    $dir = Join-Path $env:RUNNER_TEMP ("ditto-" + [guid]::NewGuid())
    Copy-Item -LiteralPath 'dist/Ditto' -Destination $dir -Recurse
    $settings = Join-Path $dir 'Ditto.Settings'
    $db = Join-Path $dir 'Ditto.db'
    $exe = Join-Path $dir 'Ditto.exe'
    if (!(Test-Path -LiteralPath "$dir/portable") -or (Test-Path -LiteralPath $db)) { throw 'Expected a clean portable copy' }
    @('[Ditto]', 'ConnectedToClipboard=0', 'EnsureConnected2=0', 'DittoHotKey=0', 'AllowFriends=0',
      'DisableRecieve=1', 'CheckForUpdates=0', 'ShowStartupMessage=0', 'DoNotHideOnDeactivate=1',
      'LanguageFile=Chinese Simplified', 'DrawThumbnail=0', 'ShowAllClipsInMainList=1', "ShowGroupsInMainList=$([int]($Name -eq 'custom-colors'))") + $Options | Set-Content -LiteralPath $settings -Encoding Unicode
    Write-Host "Starting isolated test for $Name"
    $ownedApps = [Collections.Generic.List[object]]::new()
    $app = Start-Process $exe -ArgumentList '/Disconnect' -WorkingDirectory $dir -WindowStyle Hidden -PassThru
    $ownedApps.Add($app)
    $scenarioFailure = $null
    try {
        if ($null -ne $ResizeDiagnostic) {
            $diagnosticProcess = [ordered]@{mode=$ResizeDiagnostic.mode;configuration=$Name;processId=$app.Id;temporaryPortableDirectory=$dir;
                executableSha256=(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant();startedAtUtc=[DateTime]::UtcNow.ToString('o');
                popup=$null;list=$null;initialProperties=$null;finalProperties=$null;cleanupCompleted=$false;exitCode=$null}
            $diagnosticProcess | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $ResizeDiagnostic.outputDirectory 'process.json') -Encoding utf8
        }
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
    texts = ['Project notes', 'Meeting agenda', 'Draft for review', 'Design references',
             'Source files', 'Build instructions', 'Window settings', 'Sample text',
             'Release checklist', 'Keyboard shortcuts', 'More clips']
    if sys.argv[2].startswith('preview-'):
        texts[0] = 'Preview Alpha 第一条' + chr(13) + chr(10) + 'Alpha body 唯一内容 A'
        texts[1] = 'Preview Beta 第二条' + chr(13) + chr(10) + 'Beta body 唯一内容 B'
    for i, text in enumerate(texts):
        inserted = db.execute('''INSERT INTO Main (mText,lDate,bIsGroup,lParentID,clipOrder,stickyClipOrder,lastPasteDate)
                      VALUES (?,?,0,-1,?,-2147483647,?)''', (text, int(time.time()), 11-i, int(time.time()) if i==2 else 0))
        if sys.argv[2].startswith('preview-') and i < 2:
            db.execute('INSERT INTO Data (lParentID,strClipBoardFormat,ooData) VALUES (?,?,?)',
                       (inserted.lastrowid, 'CF_UNICODETEXT', (text + chr(0)).encode('utf-16le')))
    for group_id, text, parent_id in [(1001, '项目资料', -1), (1002, 'Design notes', 1001), (1003, '待处理', 1002)]:
        db.execute('''INSERT INTO Main (lID,mText,lDate,bIsGroup,lParentID,clipOrder,stickyClipOrder)
                      VALUES (?,?,?,1,?,0,-2147483647)''', (group_id, text, int(time.time()), parent_id))
    moved = db.execute('UPDATE Main SET lParentID=1003 WHERE mText=? AND bIsGroup=0', ('More clips',))
    assert moved.rowcount == 1
    if sys.argv[2] == 'custom-colors':
        db.execute('UPDATE Main SET lDontAutoDelete=1,lShortCut=65,stickyClipOrder=1 WHERE mText=?', ('Project notes',))
        db.execute('UPDATE Main SET lParentID=1001 WHERE mText=?', ('Meeting agenda',))
'@ | python - $db $Name
        if ($LASTEXITCODE -ne 0) { throw 'Failed to create test rows' }
        Invoke-ProbeCommand $exe '/Open' $dir
        $limit = [DateTime]::UtcNow.AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 150
            $popups = @([QuickPasteProbe]::ProcessWindows($app.Id) | Where-Object {
                [QuickPasteProbe]::WindowClass($_) -in 'QPasteClass','QPasteResizeClass' -and
                [QuickPasteProbe]::GetDlgItem($_, 0x201) -ne [IntPtr]::Zero
            })
            $wnd = if ($popups.Count -eq 1) { $popups[0] } else { [IntPtr]::Zero }
            [uint32]$owner = 0
            [void][QuickPasteProbe]::GetWindowThreadProcessId($wnd, [ref]$owner)
            $list = [QuickPasteProbe]::GetDlgItem($wnd, 0x201)
            $count = if ($list -ne [IntPtr]::Zero) { [QuickPasteProbe]::SendMessage($list, 0x1004, 0, 0).ToInt32() } else { 0 } # LVM_GETITEMCOUNT
            if ($app.HasExited -or [DateTime]::UtcNow -gt $limit) { throw "Popup not ready for $Name, handle $wnd, count $count" }
        } until ($owner -eq $app.Id -and [QuickPasteProbe]::IsWindowVisible($wnd) -and $count -eq $(if ($Name -eq 'custom-colors') { 12 } else { 11 }))
        if ($null -ne $ResizeDiagnostic) {
            $diagnosticProcess.popup = $wnd.ToInt64()
            $diagnosticProcess.list = $list.ToInt64()
            $diagnosticProcess.initialProperties = Get-ResizeDiagnosticState $wnd
            $resizeFailures = [Collections.Generic.List[Exception]]::new()
            try {
                if ($ResizeDiagnostic.cornerChecks) {
                    Test-FastDesktopResize $wnd $Name $Radius -OutputDirectory $ResizeDiagnostic.outputDirectory -Edges @('left','right','top','bottom') -StepPixels @(24) -DiagnosticMode $ResizeDiagnostic.mode -CornerBackdrop -SlowProfile:([bool]$ResizeDiagnostic.slowProfile)
                } else {
                    Test-FastDesktopResize $wnd $Name $Radius -OutputDirectory $ResizeDiagnostic.outputDirectory -Edges @('bottom','left') -StepPixels @(24) -DiagnosticMode $ResizeDiagnostic.mode
                }
            } catch { $resizeFailures.Add($_.Exception) }
            finally {
                try { $diagnosticProcess.finalProperties = Get-ResizeDiagnosticState $wnd }
                catch { $resizeFailures.Add($_.Exception) }
            }
            if ($resizeFailures.Count) { throw [AggregateException]::new('Resize diagnostic or final state failed', $resizeFailures.ToArray()) }
            return 0
        }
        if ($PreviewOnly) {
            $previewErrors=[Collections.Generic.List[string]]::new()
            $previewErrorDetails=[Collections.Generic.List[object]]::new()
            try {
                Test-HoverPreview $wnd $list $app.Id $Name $PreviewSpec
            } catch {
                $previewErrors.Add("hover: $($_.Exception.Message)")
                $previewErrorDetails.Add((Get-PreviewFailureDetail $_))
            }
            if ($Name -eq 'preview-follow') {
                try {
                    Test-DescriptionPreview $wnd $list $app.Id $PreviewSpec
                } catch {
                    $previewErrors.Add("description: $($_.Exception.Message)")
                    $previewErrorDetails.Add((Get-PreviewFailureDetail $_))
                }
            }
            if ($previewErrors.Count -gt 0) {
                $failure=[InvalidOperationException]::new(($previewErrors -join '; '))
                $failure.Data['previewFailures']=$previewErrorDetails.ToArray()
                throw $failure
            }
            return 0
        }
        $initial = Get-ProbeRect $wnd
        Test-PopupSize $wnd ($initial.Right - $initial.Left) ($initial.Bottom - $initial.Top) $Radius "$Name-initial" $false
        Test-PopupSize $wnd 340 270 $Radius "$Name-small"
        Test-PopupSize $wnd 420 540 $Radius $Name
        # LVM_GETCOUNTPERPAGE reports how many complete rows fit in the list.
        $rows = [QuickPasteProbe]::SendMessage($list, 0x1028, 0, 0).ToInt32()
        if ($rows -le 0) { throw "No complete rows visible for $Name" }
        Write-Host "$Name fits $rows full rows"
        if ($Name -in 'default', 'square', 'colored-theme') { Test-ButtonStates $wnd $Name }
        if ($Name -in 'default', 'square', 'caption-top-native-scrollbar') { Test-DesktopResize $wnd $list $Name }
        if ($Name -eq 'default') {
            Test-ResizeSequence $wnd $list $Radius
            Test-AdvancedLocalization $wnd $app.Id
            Start-Sleep -Milliseconds 300
        }
        if ($Name -in 'default', 'square', 'custom-font') { Test-GroupPanel $wnd $list $app.Id $Radius $Name }
        if ($Name -eq 'colored-theme') { Test-LiveThemeReload $wnd $list $app.Id $exe $dir }
        if ($Name -eq 'custom-colors') {
            $colorFailures = [Collections.Generic.List[string]]::new()
            try { Test-ColorOverrides $wnd $list $settings }
            catch {
                $colorFailures.Add("overrides: $($_.Exception.Message)")
                Write-ColorProgress 'overrides-failed' $_.Exception.ToString()
                Write-Warning "Isolated color overrides failed; continuing the independent native editor and restart checks: $($_.Exception.Message)"
            }
            try {
                Test-ColorEditing $wnd $list $app.Id $settings $exe $dir
                Write-ColorProgress 'restart-exit' '' ([ordered]@{processId=$app.Id; popup=$wnd.ToInt64(); list=$list.ToInt64()})
                $previousProcessId = $app.Id
                Invoke-ProbeCommand $exe '/Exit' $dir
                if (!$app.WaitForExit(5000)) { throw 'The isolated app did not exit before checking saved color persistence' }
                $app = Start-Process $exe -ArgumentList '/Disconnect' -WorkingDirectory $dir -WindowStyle Hidden -PassThru
                $ownedApps.Add($app)
                $limit = [DateTime]::UtcNow.AddSeconds(15)
                do {
                    Start-Sleep -Milliseconds 100
                    $main = [regex]::Match((Get-Content -LiteralPath $settings -Raw), '(?m)^MainhWnd=(\d+)')
                    [uint32]$mainOwner = 0
                    if ($main.Success) { [void][QuickPasteProbe]::GetWindowThreadProcessId([IntPtr]([long]$main.Groups[1].Value), [ref]$mainOwner) }
                    if ($app.HasExited -or [DateTime]::UtcNow -gt $limit) { throw 'The isolated app did not restart for the saved marker color check' }
                } until ($mainOwner -eq $app.Id)
                Invoke-ProbeCommand $exe '/Open' $dir
                $limit = [DateTime]::UtcNow.AddSeconds(10)
                do {
                    Start-Sleep -Milliseconds 100
                    $popups = @([QuickPasteProbe]::ProcessWindows($app.Id) | Where-Object { [QuickPasteProbe]::WindowClass($_) -in 'QPasteClass','QPasteResizeClass' })
                    $ready = $false
                    if ($popups.Count -eq 1) {
                        $restartedList = [QuickPasteProbe]::GetDlgItem($popups[0], 0x201)
                        [QuickPasteProbe]::RequireWindow($popups[0], $app.Id, 'locate restarted marker popup')
                        [QuickPasteProbe]::RequireWindow($restartedList, $app.Id, 'locate restarted marker list')
                        $ready = [QuickPasteProbe]::SendMessageBounded($restartedList, 0x1004, 0, 0, 'read restarted marker list count').ToInt32() -eq 12
                    }
                    if ([DateTime]::UtcNow -gt $limit) { throw 'Restarted isolated popup did not appear' }
                } until ($ready)
                $wnd = $popups[0]; $list = [QuickPasteProbe]::GetDlgItem($wnd, 0x201)
                $restartedColor = Get-ColorSetting $settings 'ClipPasted'
                if ($restartedColor -ne 0xCD5B1A) { throw "Restarted isolated marker setting changed to $restartedColor" }
                Write-ColorProgress 'restart-ready' '' ([ordered]@{previousProcessId=$previousProcessId; processId=$app.Id;
                    popup=$wnd.ToInt64(); list=$list.ToInt64(); mainOwner=$mainOwner; colorRef=$restartedColor})
                [QuickPasteProbe]::ActivateChecked($wnd, $app.Id)
                Test-ColorStage $wnd $list 'restarted' @('ClipPasted')
            } catch {
                $colorFailures.Add("editing-or-restart: $($_.Exception.Message)")
                Write-ColorProgress 'editing-or-restart-failed' $_.Exception.ToString()
            }
            if ($colorFailures.Count) { throw "Isolated custom-color checks failed: $($colorFailures -join '; ')" }
            Write-ColorProgress 'completed'
        }
        if ($Name -in 'default', 'caption-top-native-scrollbar') { Test-FastDesktopResize $wnd $Name $Radius }
        return $rows
    } catch {
        $scenarioFailure = $_
        throw
    } finally {
        $cleanupErrors = [Collections.Generic.List[Exception]]::new()
        try {
            if (!$app.HasExited) {
                try { Invoke-ProbeCommand $exe '/Exit' $dir }
                catch { $cleanupErrors.Add($_.Exception); Write-Warning "Isolated exit command failed during cleanup: $($_.Exception.Message)" }
                finally {
                    if (!$app.HasExited -and !$app.WaitForExit(5000)) { $app.Kill(); [void]$app.WaitForExit(5000) }
                }
            }
        } catch { $cleanupErrors.Add($_.Exception) }
        finally {
            try {
                if ($null -ne $ResizeDiagnostic -and $null -ne $diagnosticProcess) {
                    $diagnosticProcess.cleanupCompleted = $app.HasExited
                    if ($app.HasExited) { $diagnosticProcess.exitCode = $app.ExitCode }
                    $diagnosticProcess | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $ResizeDiagnostic.outputDirectory 'process.json') -Encoding utf8
                }
            } catch { $cleanupErrors.Add($_.Exception) }
            finally {
                foreach ($ownedApp in $ownedApps) {
                    try { $ownedApp.Dispose() } catch { $cleanupErrors.Add($_.Exception) }
                }
            }
        }
        if ($cleanupErrors.Count) {
            if ($null -ne $scenarioFailure) { $cleanupErrors.Insert(0,$scenarioFailure.Exception) }
            throw [AggregateException]::new('Isolated scenario failed during cleanup', $cleanupErrors.ToArray())
        }
    }
}

function Save-ProbeCheckpoint {
    [ordered]@{environment='Isolated GitHub-hosted Windows'; dpiCoverage='Actual runner DPI only; no fabricated WM_DPICHANGED. Real high-DPI startup and monitor migration require physical-machine testing.';
        resizeDesktopEnvironment=$script:resizeDesktopEnvironment; scenarioFailures=@($script:scenarioFailures);
        activeScenario=$script:activeScenario; checks=$script:probeResults} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath 'checks/window-checks.json' -Encoding utf8
}

function Invoke-ProbeScenario([string]$Name, [int]$Radius, [string[]]$Options) {
    $script:activeScenario = $Name
    Save-ProbeCheckpoint
    try { return (Test-QuickPaste $Name $Radius $Options) }
    catch {
        if ($Name -eq 'custom-colors') { Write-ColorProgress 'failed' $_.Exception.ToString() }
        $script:scenarioFailures.Add($Name)
        $script:probeResults.Add([ordered]@{name="scenario-failed-$Name"; failure=$_.Exception.ToString();failureDetails=(Get-PreviewFailureDetail $_)})
        Write-Warning "Isolated scenario $Name failed; continuing independent configurations: $($_.Exception.Message)"
        return $null
    } finally {
        $script:activeScenario = $null
        Save-ProbeCheckpoint
    }
}

function Invoke-PreviewScenario([string]$Name, [int]$ConfiguredRadius, [int]$ResolvedRadius, [string]$Theme, [bool]$OverrideColors, [bool]$RestoreColors = $false) {
    $spec = @{configuredRadius=$ConfiguredRadius;resolvedRadius=$ResolvedRadius;quickPasteRadius=12;theme=$Theme;
        background=0xF0F0F0;foreground=0;border=0xCCCCCC;overrideColors=$OverrideColors;restoreThemeColors=$RestoreColors;
        fontFace='Consolas';fontLogicalHeight=-20;fontWeight=500}
    if ($Theme -eq 'Selenized Dark') { $spec.background=0x665B32;$spec.foreground=0xD9D8CA;$spec.border=0x8F8972 }
    if ($OverrideColors) { $spec.background=0x402C18;$spec.foreground=0xB4DCF0;$spec.border=0x9B4BC3 }
    $settings = @('QuickPasteCornerRadius=12',"PreviewCornerRadius=$ConfiguredRadius","Theme2=$Theme",'CaptionPos=4','ToolTipTimeout=15000')
    if ($OverrideColors -or $RestoreColors) {
        foreach ($color in @(@('PreviewBG','background'),@('PreviewText','foreground'),@('PreviewBorder','border'))) {
            $value = if ($RestoreColors) { -1 } else { $spec[$color[1]] }
            $settings += "UiColor$($color[0])=$value"
        }
    }
    $settings += @('[DisplayFont6]','FaceName=Consolas','Height=-20','Weight=500','CharSet=1','Quality=5')
    try { [void](Test-QuickPaste $Name 12 $settings $true $spec) }
    catch {
        $script:previewFailures.Add("${Name}: $($_.Exception.Message)")
        $script:previewFailureDetails.Add([ordered]@{name=$Name;failure=(Get-PreviewFailureDetail $_)})
        $script:scenarioFailures.Add($Name)
        Save-PreviewCheckpoint "$Name-failed"
        Write-Warning "Isolated preview $Name failed; continuing independent configurations: $($_.Exception.Message)"
    }
}

# Loading definitions compiles helpers without starting Ditto, moving input, or changing display settings.
if ($DefinitionsOnly) { return }

# Inspect physical pixels even if the runner's display scaling changes in the future.
[void][QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
New-Item -ItemType Directory -Path checks -Force | Out-Null
$script:scenarioFailures = [Collections.Generic.List[string]]::new()
$script:previewChecks = [Collections.Generic.List[object]]::new()
$script:previewFailures = [Collections.Generic.List[string]]::new()
$script:previewFailureDetails = [Collections.Generic.List[object]]::new()
$script:previewStage = 'not-started'
Save-PreviewCheckpoint 'not-started'
$script:resizeDesktopEnvironment = [ordered]@{setting='SPI_DRAGFULLWINDOWS'; original=$null; enabled=$null; restored=$null; persistedToProfile=$false; broadcast=$false}
$originalFullWindowDragging = $null
try {
    # Executed only after the hosted-runner guard at the top of this script.
    # Outline-only dragging otherwise enters/exits sizing without any live WM_SIZE.
    $originalFullWindowDragging = [QuickPasteProbe]::GetFullWindowDragging()
    $script:resizeDesktopEnvironment.original = $originalFullWindowDragging
    [QuickPasteProbe]::SetFullWindowDragging($true)
    $script:resizeDesktopEnvironment.enabled = [QuickPasteProbe]::GetFullWindowDragging()
    if (!$script:resizeDesktopEnvironment.enabled) { throw 'Could not enable live window contents while dragging on the isolated runner' }
    $defaultRows = Invoke-ProbeScenario 'default' 12 @()
    $squareRows = Invoke-ProbeScenario 'square' 0 @('QuickPasteCornerRadius=0', 'FirstTenHotKeysFontSize=14', 'ShowIfClipWasPasted=0', 'ShowScrollBar=1')
    $singleLine = @('QuickPasteCornerRadius=24', 'FirstTenHotKeysFontSize=24', 'LinesPerRow=1')
    $largeRows = Invoke-ProbeScenario 'large' 24 $singleLine
    $hiddenRows = Invoke-ProbeScenario 'hidden' 24 ($singleLine + 'ShowTextForFirstTenHotKeys=0')
    if ($null -ne $defaultRows -and $null -ne $squareRows -and $null -ne $largeRows -and $null -ne $hiddenRows -and
        ($defaultRows -ne $squareRows -or $largeRows -ge $hiddenRows)) {
        $script:scenarioFailures.Add('row-height-comparison')
        $script:probeResults.Add([ordered]@{name='scenario-failed-row-height-comparison'; failure='Unexpected row height when changing or hiding the shortcut digits'})
    }
    # Default caption is right. Cover the remaining edges and native scrollbar mode.
    [void](Invoke-ProbeScenario 'caption-bottom' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=2'))
    [void](Invoke-ProbeScenario 'caption-left' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=3'))
    [void](Invoke-ProbeScenario 'caption-top-native-scrollbar' 24 @('QuickPasteCornerRadius=24', 'CaptionPos=4', 'UseModernScrollBar=0', 'ShowScrollBar=1'))
    [void](Invoke-ProbeScenario 'custom-font' 12 @('[DisplayFont6]', 'FaceName=Consolas', 'Height=-20', 'Weight=500', 'CharSet=1', 'Quality=5'))
    [void](Invoke-ProbeScenario 'colored-theme' 12 @('Theme2=Selenized Dark', 'ShowScrollBar=1'))
    $colorOptions = @('Theme2=(Default)', 'ShowScrollBar=1', 'ShowIfClipWasPasted=1', 'FindAsYouType=1')
    foreach ($role in $script:uiColorRgb.Keys) {
        $rgb = $script:uiColorRgb[$role]
        $color = [int]$rgb[0] -bor ([int]$rgb[1] -shl 8) -bor ([int]$rgb[2] -shl 16)
        $colorOptions += "UiColor$role=$color"
    }
    [void](Invoke-ProbeScenario 'custom-colors' 12 $colorOptions)
    Invoke-PreviewScenario 'preview-follow' -1 12 '(Default)' $false
    Invoke-PreviewScenario 'preview-square' 0 0 '(Default)' $true
    Invoke-PreviewScenario 'preview-round' 24 24 '(Default)' $true
    Invoke-PreviewScenario 'preview-restored' -1 12 '(Default)' $false $true
    Invoke-PreviewScenario 'preview-colored' -1 12 'Selenized Dark' $false
    Save-PreviewCheckpoint 'completed'
    if ($script:scenarioFailures.Count) { throw "Isolated window scenarios failed: $($script:scenarioFailures -join ', ')" }
} finally {
    try {
        if ($null -ne $originalFullWindowDragging) {
            [QuickPasteProbe]::SetFullWindowDragging($originalFullWindowDragging)
            $script:resizeDesktopEnvironment.restored = [QuickPasteProbe]::GetFullWindowDragging()
            if ($script:resizeDesktopEnvironment.restored -ne $originalFullWindowDragging) { throw 'Could not restore the isolated runner live-drag setting' }
        }
    } finally {
        Save-ProbeCheckpoint
        Save-PreviewCheckpoint $script:previewStage
    }
}
