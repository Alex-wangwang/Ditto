# Run only on a clean GitHub-hosted Windows runner. Never use a desktop user's Ditto instance.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    (Get-Process -Name Ditto -ErrorAction SilentlyContinue)) { throw 'Expected an isolated GitHub runner' }

# Enable read-only paint counters only in these disposable test processes.
$env:DITTO_QUICK_PASTE_PROBE = '1'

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

# Inspect physical pixels even if the runner's display scaling changes in the future.
[void][QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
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
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, 'Pasted indicator')
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-color-english-search').Dispose()
        [void][QuickPasteProbe]::SendText($filter, 0xC, 0, '已粘贴竖条')
        Start-Sleep -Milliseconds 150
        (Save-ProbeImage $dialog 'advanced-color-chinese-search').Dispose()
        $script:probeResults.Add([ordered]@{name='advanced-chinese'; actualDpi=[QuickPasteProbe]::GetDpiForWindow($dialog);
            title=(Get-ProbeText $dialog); translatedControls=3; searchTerms=@('Web search', '圆角', 'Pasted indicator', '已粘贴竖条');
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
    try {
        if (!$command.WaitForExit(10000)) { throw "Isolated Ditto command $Argument did not return within 10 seconds" }
        if ($command.ExitCode -ne 0) { throw "Isolated Ditto command $Argument exited with $($command.ExitCode)" }
    } finally {
        if (!$command.HasExited) { $command.Kill(); [void]$command.WaitForExit(5000) }
        $command.Dispose()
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
      'LanguageFile=Chinese Simplified', 'DrawThumbnail=0', 'ShowAllClipsInMainList=1', "ShowGroupsInMainList=$([int]($Name -eq 'custom-colors'))") + $Options | Set-Content -LiteralPath $settings -Encoding Unicode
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
        return $rows
    } finally {
        if (!$app.HasExited) {
            try { Invoke-ProbeCommand $exe '/Exit' $dir }
            catch { Write-Warning "Isolated exit command failed during cleanup: $($_.Exception.Message)" }
            finally {
                if (!$app.HasExited -and !$app.WaitForExit(5000)) { $app.Kill(); [void]$app.WaitForExit(5000) }
            }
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
        $script:probeResults.Add([ordered]@{name="scenario-failed-$Name"; failure=$_.Exception.ToString()})
        Write-Warning "Isolated scenario $Name failed; continuing independent configurations: $($_.Exception.Message)"
        return $null
    } finally {
        $script:activeScenario = $null
        Save-ProbeCheckpoint
    }
}

New-Item -ItemType Directory -Path checks -Force | Out-Null
$script:scenarioFailures = [Collections.Generic.List[string]]::new()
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
    }
}
