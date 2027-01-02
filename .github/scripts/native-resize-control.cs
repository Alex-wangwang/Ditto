// Isolated CI only: one native HWND in the PowerShell host, never a Ditto window.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class NativeResizeControl : IDisposable
{
    public const uint MarkerMagic = 0x52435A31;
    public const int MarkerColumns = 16, MarkerRows = 8, MarkerCell = 3, MarkerInset = 8;
    public const int MarkerWidth = 48, MarkerHeight = 24;
    public const int MaximumPaintEvents = 4096, MaximumSizeEvents = 4096, MaximumErrors = 256;
    public sealed class MarkerEvidence
    {
        public bool Valid;
        public uint Magic, Generation, Checksum, ExpectedChecksum;
        public int Width, Height, X, Y;
        public string Error;
        internal MarkerEvidence Copy() { return (MarkerEvidence)MemberwiseClone(); }
    }
    public sealed class PaintEvidence
    {
        public uint Generation;
        public long BeginTick, BitBltStartTick, BitBltEndTick, FlushStartTick, FlushEndTick, EndPaintTick, CompleteTick;
        public int ClientWidth, ClientHeight, OuterWidth, OuterHeight, PaintLeft, PaintTop, PaintRight, PaintBottom;
        public bool PaintRegionCoversClient;
        public bool FullInvalidateReturned, BeginPaintAttempted, BeginPaintSucceeded, BitBltAttempted, BitBltReturned, GdiFlushAttempted, GdiFlushReturned, EndPaintAttempted, EndPaintReturned;
        public int BitBltError, GdiFlushError, EndPaintError;
        public bool SourceSelectionRestored, BitmapDeleted, MemoryDcDeleted;
        public MarkerEvidence TopLeftMarker, BottomRightMarker;
        public string[] Errors, CleanupErrors;
        internal PaintEvidence Copy()
        {
            PaintEvidence result = (PaintEvidence)MemberwiseClone();
            result.TopLeftMarker = TopLeftMarker == null ? null : TopLeftMarker.Copy();
            result.BottomRightMarker = BottomRightMarker == null ? null : BottomRightMarker.Copy();
            result.Errors = (string[])Errors.Clone(); result.CleanupErrors = (string[])CleanupErrors.Clone(); return result;
        }
    }
    public sealed class SizeEvidence
    {
        public long BeginTick, CompleteTick;
        public int Width, Height;
        public bool InSizeMove, InvalidateReturned, UpdateWindowReturned;
        public int InvalidateError, UpdateWindowError;
        internal SizeEvidence Copy() { return (SizeEvidence)MemberwiseClone(); }
    }
    public sealed class Evidence
    {
        public string Kind, ProcessIdentity, PatternContract, ClassName, ActualClassName;
        public int ProcessId, UiThreadId, InitialLeft, InitialTop, InitialWidth, InitialHeight, ChildWindowCount;
        public long Window, CreatedWindow, ClockFrequency, CreatedTick, ClosedTick, Style, ExtendedStyle;
        public uint PaintGeneration;
        public long WM_SIZE, WM_PAINT, WM_ERASEBKGND, WM_NCPAINT, WM_ENTERSIZEMOVE, WM_EXITSIZEMOVE, LiveResizePaint;
        public bool UiReady, ThreadExited, DisposeRequested, Disposed, ClassUnregistered, WindowDestroyed, ClientMatchesOuter;
        public int PaintEventLimit, SizeEventLimit, ErrorLimit, PaintEventCount, SizeEventCount, RejectedPaintEvents, RejectedSizeEvents, RejectedErrors;
        public PaintEvidence[] PaintEvents;
        public SizeEvidence[] SizeEvents;
        public string[] Errors, CleanupErrors;
    }

    private readonly object gate = new object();
    private readonly ManualResetEventSlim ready = new ManualResetEventSlim(false), exited = new ManualResetEventSlim(false);
    private readonly List<PaintEvidence> paints = new List<PaintEvidence>();
    private readonly List<SizeEvidence> sizes = new List<SizeEvidence>();
    private readonly List<string> errors = new List<string>(), cleanupErrors = new List<string>();
    private readonly int initialLeft, initialTop, initialWidth, initialHeight, processId;
    private readonly Thread uiThread;
    private readonly WindowProc callback;
    private readonly string className = "Ditto.NativeResizeControl." + Guid.NewGuid().ToString("N");
    private IntPtr window, module;
    private uint uiThreadId, generation;
    private long createdTick, closedTick, actualStyle, actualExtendedStyle, createdWindow;
    private long sizeCount, paintCount, eraseCount, ncCount, enterCount, exitCount, liveCount;
    private string actualClassName;
    private int childCount, rejectedPaints, rejectedSizes, rejectedErrors;
    private bool inSizeMove, disposeRequested, disposed, classUnregistered, windowDestroyed, uiReady, uiExited, clientMatchesOuter;

    private NativeResizeControl(int left, int top, int width, int height)
    {
        ValidatePatternSize(width, height);
        initialLeft = left; initialTop = top; initialWidth = width; initialHeight = height;
        using (Process process = Process.GetCurrentProcess()) processId = process.Id;
        callback = WndProc;
        uiThread = new Thread(UiMain); uiThread.IsBackground = true;
        uiThread.Name = "Isolated native resize control"; uiThread.SetApartmentState(ApartmentState.STA);
    }
    public static NativeResizeControl Start(int left, int top, int width, int height)
    {
        if (IntPtr.Size != 8) throw new InvalidOperationException("Native resize control requires an x64 host");
        NativeResizeControl control = new NativeResizeControl(left, top, width, height);
        control.uiThread.Start();
        if (!control.ready.Wait(5000))
        {
            control.RecordError("Native control creation timed out after 5000ms", false); control.Dispose();
            throw StartupFailure("Native control creation timed out", control.SnapshotEvidence());
        }
        Evidence evidence = control.SnapshotEvidence();
        if (!evidence.UiReady || evidence.Window == 0 || evidence.ThreadExited || evidence.WindowDestroyed || evidence.Errors.Length != 0 || evidence.CleanupErrors.Length != 0 || evidence.RejectedErrors != 0)
        {
            control.Dispose(); evidence = control.SnapshotEvidence();
            throw StartupFailure("Native control creation failed", evidence);
        }
        return control;
    }
    public IntPtr Handle { get { lock (gate) return window; } }
    private static Exception StartupFailure(string reason, Evidence evidence)
    {
        InvalidOperationException failure = new InvalidOperationException(reason + ": " + String.Join(" | ", evidence.Errors) + " | cleanup: " + String.Join(" | ", evidence.CleanupErrors) + " | rejected errors=" + evidence.RejectedErrors);
        failure.Data["NativeResizeControlEvidence"] = evidence; return failure;
    }
    public Evidence SnapshotEvidence()
    {
        lock (gate)
        {
            PaintEvidence[] paintCopies = new PaintEvidence[paints.Count]; for (int i = 0; i < paints.Count; i++) paintCopies[i] = paints[i].Copy();
            SizeEvidence[] sizeCopies = new SizeEvidence[sizes.Count]; for (int i = 0; i < sizes.Count; i++) sizeCopies[i] = sizes[i].Copy();
            return new Evidence {
                Kind = "isolated-native-single-hwnd-resize-control",
                ProcessIdentity = "PowerShell-hosted native control; not Ditto; no child HWNDs, custom nonclient painting, or window region",
                PatternContract = "BGR32 top-down; TL(8,8), BR(width-56,height-32); 16x8 cells of 3px; row-major LSB-first 128 bits: magic LE32=0x52435A31,width LE16,height LE16,generation LE32,FNV1a32 over first 12 bytes; zero RGB(64,192,128), one RGB(224,96,192); all channels >8; generation changes only markers",
                ProcessId = processId, UiThreadId = (int)uiThreadId, InitialLeft = initialLeft, InitialTop = initialTop, InitialWidth = initialWidth, InitialHeight = initialHeight,
                Window = window.ToInt64(), CreatedWindow = createdWindow, ClockFrequency = Stopwatch.Frequency, CreatedTick = createdTick, ClosedTick = closedTick,
                ClassName = className, ActualClassName = actualClassName, Style = actualStyle, ExtendedStyle = actualExtendedStyle, ChildWindowCount = childCount, ClientMatchesOuter = clientMatchesOuter,
                PaintGeneration = generation, WM_SIZE = sizeCount, WM_PAINT = paintCount, WM_ERASEBKGND = eraseCount, WM_NCPAINT = ncCount, WM_ENTERSIZEMOVE = enterCount, WM_EXITSIZEMOVE = exitCount, LiveResizePaint = liveCount,
                UiReady = uiReady, ThreadExited = uiExited, DisposeRequested = disposeRequested, Disposed = disposed, ClassUnregistered = classUnregistered, WindowDestroyed = windowDestroyed,
                PaintEventLimit = MaximumPaintEvents, SizeEventLimit = MaximumSizeEvents, ErrorLimit = MaximumErrors, PaintEventCount = paints.Count, SizeEventCount = sizes.Count, RejectedPaintEvents = rejectedPaints, RejectedSizeEvents = rejectedSizes, RejectedErrors = rejectedErrors,
                PaintEvents = paintCopies, SizeEvents = sizeCopies, Errors = errors.ToArray(), CleanupErrors = cleanupErrors.ToArray()
            };
        }
    }
    public static uint MarkerChecksum(byte[] payload)
    {
        if (payload == null || payload.Length != 12) throw new ArgumentException("Marker payload must have 12 bytes");
        uint value = 2166136261; unchecked { for (int i = 0; i < payload.Length; i++) value = (value ^ payload[i]) * 16777619; } return value;
    }
    private static void ValidatePatternSize(int width, int height)
    {
        if (width < 128 || height < 96 || width > 4096 || height > 4096) throw new ArgumentOutOfRangeException("size", "Native pattern must be 128..4096 by 96..4096");
    }
    private static void WriteU32(byte[] bytes, int offset, uint value) { for (int i = 0; i < 4; i++) bytes[offset + i] = (byte)(value >> (8 * i)); }
    private static uint ReadU32(byte[] bytes, int offset) { return (uint)bytes[offset] | ((uint)bytes[offset + 1] << 8) | ((uint)bytes[offset + 2] << 16) | ((uint)bytes[offset + 3] << 24); }
    private static byte[] MarkerBytes(int width, int height, uint value)
    {
        byte[] bytes = new byte[16]; WriteU32(bytes, 0, MarkerMagic);
        bytes[4] = (byte)width; bytes[5] = (byte)(width >> 8); bytes[6] = (byte)height; bytes[7] = (byte)(height >> 8); WriteU32(bytes, 8, value);
        byte[] payload = new byte[12]; Array.Copy(bytes, payload, 12); WriteU32(bytes, 12, MarkerChecksum(payload)); return bytes;
    }
    public static byte[] BuildPatternBgr32(int width, int height, uint value)
    {
        ValidatePatternSize(width, height); byte[] pixels = new byte[checked(width * height * 4)];
        for (int y = 0; y < height; y++) for (int x = 0; x < width; x++)
        {
            int i = (y * width + x) * 4;
            pixels[i] = (byte)(96 + ((x / 12 + y / 12) % 2) * 40); pixels[i + 1] = (byte)(136 + ((x / 24) % 3) * 24); pixels[i + 2] = (byte)(168 + ((y / 24) % 3) * 24); pixels[i + 3] = 255;
            if (x < 4 || y < 4 || x >= width - 4 || y >= height - 4) { pixels[i] = 224; pixels[i + 1] = 176; pixels[i + 2] = 64; }
            if (x >= width - 8 && x < width - 4) { pixels[i] = 80; pixels[i + 1] = 208; pixels[i + 2] = 224; }
            if (y >= height - 8 && y < height - 4) { pixels[i] = 208; pixels[i + 1] = 80; pixels[i + 2] = 224; }
        }
        byte[] marker = MarkerBytes(width, height, value); DrawMarker(pixels, width, 8, 8, marker); DrawMarker(pixels, width, width - 56, height - 32, marker); return pixels;
    }
    private static void DrawMarker(byte[] pixels, int width, int left, int top, byte[] marker)
    {
        for (int bit = 0; bit < 128; bit++)
        {
            bool one = (marker[bit / 8] & (1 << (bit % 8))) != 0;
            for (int y = 0; y < 3; y++) for (int x = 0; x < 3; x++)
            {
                int i = ((top + bit / 16 * 3 + y) * width + left + bit % 16 * 3 + x) * 4;
                pixels[i] = one ? (byte)192 : (byte)128; pixels[i + 1] = one ? (byte)96 : (byte)192; pixels[i + 2] = one ? (byte)224 : (byte)64; pixels[i + 3] = 255;
            }
        }
    }
    public static MarkerEvidence DecodeMarkerBgr32(byte[] pixels, int width, int height, int left, int top)
    {
        MarkerEvidence evidence = new MarkerEvidence { X = left, Y = top };
        if (pixels == null || width <= 0 || height <= 0 || (long)width * height * 4 != pixels.LongLength || left < 0 || top < 0 || (long)left + 48 > width || (long)top + 24 > height) { evidence.Error = "Marker buffer or bounds invalid"; return evidence; }
        byte[] bytes = new byte[16];
        for (int bit = 0; bit < 128; bit++)
        {
            int found = -1;
            for (int y = 0; y < 3; y++) for (int x = 0; x < 3; x++)
            {
                int i = ((top + bit / 16 * 3 + y) * width + left + bit % 16 * 3 + x) * 4;
                int value = pixels[i] == 128 && pixels[i + 1] == 192 && pixels[i + 2] == 64 ? 0 : pixels[i] == 192 && pixels[i + 1] == 96 && pixels[i + 2] == 224 ? 1 : -1;
                if (value < 0 || found >= 0 && value != found) { evidence.Error = "Marker cell contains unexpected or mixed RGB pixels"; return evidence; } found = value;
            }
            if (found == 1) bytes[bit / 8] |= (byte)(1 << (bit % 8));
        }
        evidence.Magic = ReadU32(bytes, 0); evidence.Width = bytes[4] | bytes[5] << 8; evidence.Height = bytes[6] | bytes[7] << 8; evidence.Generation = ReadU32(bytes, 8); evidence.Checksum = ReadU32(bytes, 12);
        byte[] payload = new byte[12]; Array.Copy(bytes, payload, 12); evidence.ExpectedChecksum = MarkerChecksum(payload);
        evidence.Valid = evidence.Magic == MarkerMagic && evidence.Checksum == evidence.ExpectedChecksum && evidence.Width >= 128 && evidence.Width <= 4096 && evidence.Height >= 96 && evidence.Height <= 4096;
        if (!evidence.Valid) evidence.Error = "Marker magic/checksum/dimensions invalid"; return evidence;
    }
    private void RecordError(string value, bool cleanup)
    {
        lock (gate) { List<string> target = cleanup ? cleanupErrors : errors; if (errors.Count + cleanupErrors.Count < MaximumErrors) target.Add(value); else rejectedErrors++; }
    }
    private static string Failure(string api) { return api + " failed; Win32=" + Marshal.GetLastWin32Error(); }
    private bool SetCounter(IntPtr hwnd, string name, long value)
    {
        if (SetProp(hwnd, name, new IntPtr(value))) return true; RecordError(Failure("SetProp(" + name + ")"), false); return false;
    }
    private void RequestClose(IntPtr hwnd, string reason)
    {
        try { if (!PostMessage(hwnd, 16, IntPtr.Zero, IntPtr.Zero)) RecordError(Failure("PostMessage WM_CLOSE after " + reason), true); }
        catch (Exception exception) { RecordError("PostMessage WM_CLOSE after " + reason + ": " + exception, true); }
    }
    private void CountMessage(IntPtr hwnd, uint message)
    {
        string name = null; long value = 0;
        lock (gate)
        {
            switch (message) { case 5: name = "WM_SIZE"; value = ++sizeCount; break; case 15: name = "WM_PAINT"; value = ++paintCount; break; case 20: name = "WM_ERASEBKGND"; value = ++eraseCount; break; case 133: name = "WM_NCPAINT"; value = ++ncCount; break; case 561: name = "WM_ENTERSIZEMOVE"; value = ++enterCount; break; case 562: name = "WM_EXITSIZEMOVE"; value = ++exitCount; break; }
        }
        if (name != null && !SetCounter(hwnd, "Ditto.Probe." + name, value)) RequestClose(hwnd, "property failure");
    }
    private void UiMain()
    {
        ushort atom = 0; IntPtr previousDpi = IntPtr.Zero;
        try
        {
            uiThreadId = GetCurrentThreadId(); module = GetModuleHandle(null);
            previousDpi = SetThreadDpiAwarenessContext(new IntPtr(-4)); if (previousDpi == IntPtr.Zero) throw new InvalidOperationException(Failure("SetThreadDpiAwarenessContext"));
            lock (gate) if (disposeRequested) throw new InvalidOperationException("Disposed during startup");
            WNDCLASSEX definition = new WNDCLASSEX { cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX)), lpfnWndProc = callback, hInstance = module, lpszClassName = className, hCursor = LoadCursor(IntPtr.Zero, new IntPtr(32512)) };
            atom = RegisterClassEx(ref definition); if (atom == 0) throw new InvalidOperationException(Failure("RegisterClassEx"));
            IntPtr created = CreateWindowEx(0x00040000, className, "Isolated native resize control", 0x80040000, initialLeft, initialTop, initialWidth, initialHeight, IntPtr.Zero, IntPtr.Zero, module, IntPtr.Zero);
            if (created == IntPtr.Zero) throw new InvalidOperationException(Failure("CreateWindowEx"));
            lock (gate) { window = created; createdWindow = created.ToInt64(); createdTick = Stopwatch.GetTimestamp(); }
            StringBuilder actualClass = new StringBuilder(256); if (GetClassName(created, actualClass, actualClass.Capacity) == 0) throw new InvalidOperationException(Failure("GetClassName"));
            RECT outer, client; if (!GetWindowRect(created, out outer) || !GetClientRect(created, out client)) throw new InvalidOperationException(Failure("Initial geometry"));
            lock (gate) { actualClassName = actualClass.ToString(); actualStyle = GetWindowLongPtr(created, -16).ToInt64(); actualExtendedStyle = GetWindowLongPtr(created, -20).ToInt64(); childCount = GetWindow(created, 5) == IntPtr.Zero ? 0 : 1; clientMatchesOuter = outer.Right - outer.Left == client.Right - client.Left && outer.Bottom - outer.Top == client.Bottom - client.Top; }
            if (!clientMatchesOuter || childCount != 0 || actualClassName != className) throw new InvalidOperationException("Native single-HWND/full-client identity mismatch");
            foreach (string name in new string[] { "WM_SIZE", "WM_PAINT", "WM_ERASEBKGND", "WM_NCPAINT", "WM_ENTERSIZEMOVE", "WM_EXITSIZEMOVE" })
            {
                long value = name == "WM_SIZE" ? sizeCount : name == "WM_PAINT" ? paintCount : name == "WM_ERASEBKGND" ? eraseCount : name == "WM_NCPAINT" ? ncCount : name == "WM_ENTERSIZEMOVE" ? enterCount : exitCount;
                if (!SetCounter(created, "Ditto.Probe." + name, value)) throw new InvalidOperationException("Initial message property publication failed");
            }
            if (!SetCounter(created, "Ditto.Probe.LiveResizePaint", liveCount)) throw new InvalidOperationException("Initial live-paint publication failed");
            lock (gate) if (disposeRequested) throw new InvalidOperationException("Disposed during window creation");
            ShowWindow(created, 4); if (!UpdateWindow(created)) RecordError(Failure("Initial UpdateWindow"), false);
            lock (gate) uiReady = true; ready.Set();
            MSG message; int result;
            while ((result = GetMessage(out message, IntPtr.Zero, 0, 0)) > 0) { TranslateMessage(ref message); DispatchMessage(ref message); }
            if (result < 0) RecordError(Failure("GetMessage"), false);
        }
        catch (Exception exception) { RecordError(exception.ToString(), false); }
        finally
        {
            IntPtr owned; lock (gate) owned = window;
            try { if (owned != IntPtr.Zero && IsWindow(owned) && !DestroyWindow(owned)) RecordError(Failure("Final DestroyWindow"), true); }
            catch (Exception exception) { RecordError("Final DestroyWindow: " + exception, true); }
            try { if (atom != 0) { bool removed = UnregisterClass(className, module); lock (gate) classUnregistered = removed; if (!removed) RecordError(Failure("UnregisterClass"), true); } }
            catch (Exception exception) { RecordError("UnregisterClass: " + exception, true); }
            try { if (previousDpi != IntPtr.Zero && SetThreadDpiAwarenessContext(previousDpi) == IntPtr.Zero) RecordError(Failure("Restore thread DPI context"), true); }
            catch (Exception exception) { RecordError("Restore thread DPI context: " + exception, true); }
            lock (gate) { uiExited = true; closedTick = Stopwatch.GetTimestamp(); } ready.Set(); exited.Set();
        }
    }
    private IntPtr WndProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam)
    {
        try
        {
            CountMessage(hwnd, message);
            switch (message)
            {
                case 131: return IntPtr.Zero; // WM_NCCALCSIZE: full client, no custom NC surface.
                case 132: return new IntPtr(HitTest(hwnd, lParam));
                case 20: return new IntPtr(1);
                case 561: inSizeMove = true; break;
                case 562: inSizeMove = false; break;
                case 5: OnSize(hwnd); return IntPtr.Zero;
                case 15: OnPaint(hwnd); return IntPtr.Zero;
                case 16: if (!DestroyWindow(hwnd)) RecordError(Failure("WM_CLOSE DestroyWindow"), true); return IntPtr.Zero;
                case 2: lock (gate) { windowDestroyed = true; if (window == hwnd) window = IntPtr.Zero; } PostQuitMessage(0); return IntPtr.Zero;
            }
            return DefWindowProc(hwnd, message, wParam, lParam);
        }
        catch (Exception exception) { RecordError("WndProc message " + message + ": " + exception, false); RequestClose(hwnd, "WndProc failure"); return IntPtr.Zero; }
    }
    private int HitTest(IntPtr hwnd, IntPtr position)
    {
        RECT bounds; if (!GetWindowRect(hwnd, out bounds)) throw new InvalidOperationException(Failure("HitTest GetWindowRect"));
        long packed = position.ToInt64(); int x = unchecked((short)(packed & 65535)), y = unchecked((short)((packed >> 16) & 65535));
        bool left = x < bounds.Left + 6, right = x >= bounds.Right - 6, top = y < bounds.Top + 6, bottom = y >= bounds.Bottom - 6;
        if (top && left) return 13; if (top && right) return 14; if (bottom && left) return 16; if (bottom && right) return 17;
        if (left) return 10; if (right) return 11; if (top) return 12; if (bottom) return 15; return 1;
    }
    private void OnSize(IntPtr hwnd)
    {
        SizeEvidence evidence = new SizeEvidence { BeginTick = Stopwatch.GetTimestamp(), InSizeMove = inSizeMove };
        RECT client; if (!GetClientRect(hwnd, out client)) throw new InvalidOperationException(Failure("OnSize GetClientRect"));
        evidence.Width = client.Right - client.Left; evidence.Height = client.Bottom - client.Top;
        evidence.InvalidateReturned = InvalidateRect(hwnd, IntPtr.Zero, false); if (!evidence.InvalidateReturned) evidence.InvalidateError = Marshal.GetLastWin32Error();
        evidence.UpdateWindowReturned = UpdateWindow(hwnd); if (!evidence.UpdateWindowReturned) evidence.UpdateWindowError = Marshal.GetLastWin32Error();
        if (inSizeMove) { lock (gate) liveCount++; if (!SetCounter(hwnd, "Ditto.Probe.LiveResizePaint", liveCount)) RequestClose(hwnd, "live-paint property failure"); }
        evidence.CompleteTick = Stopwatch.GetTimestamp();
        bool overflow; lock (gate) { overflow = sizes.Count >= MaximumSizeEvents; if (overflow) rejectedSizes++; else sizes.Add(evidence); }
        if (!evidence.InvalidateReturned || !evidence.UpdateWindowReturned || overflow) { RecordError("OnSize invalidation/update failed or event capacity exceeded", false); RequestClose(hwnd, "OnSize failure"); }
    }
    private void OnPaint(IntPtr hwnd)
    {
        PaintEvidence evidence = new PaintEvidence { BeginTick = Stopwatch.GetTimestamp() };
        List<string> localErrors = new List<string>(), localCleanup = new List<string>();
        IntPtr dc = IntPtr.Zero, memory = IntPtr.Zero, bitmap = IntPtr.Zero, previous = IntPtr.Zero;
        PAINTSTRUCT paint = new PAINTSTRUCT();
        try
        {
            lock (gate) { if (generation == UInt32.MaxValue) throw new InvalidOperationException("Paint generation exhausted"); evidence.Generation = ++generation; }
            evidence.FullInvalidateReturned = InvalidateRect(hwnd, IntPtr.Zero, false); if (!evidence.FullInvalidateReturned) throw new InvalidOperationException(Failure("Paint full-client invalidation"));
            evidence.BeginPaintAttempted = true; dc = BeginPaint(hwnd, out paint); evidence.BeginPaintSucceeded = dc != IntPtr.Zero;
            if (!evidence.BeginPaintSucceeded) throw new InvalidOperationException(Failure("BeginPaint"));
            RECT client, outer; if (!GetClientRect(hwnd, out client) || !GetWindowRect(hwnd, out outer)) throw new InvalidOperationException(Failure("Paint geometry"));
            evidence.ClientWidth = client.Right - client.Left; evidence.ClientHeight = client.Bottom - client.Top; evidence.OuterWidth = outer.Right - outer.Left; evidence.OuterHeight = outer.Bottom - outer.Top;
            evidence.PaintLeft = paint.paint.Left; evidence.PaintTop = paint.paint.Top; evidence.PaintRight = paint.paint.Right; evidence.PaintBottom = paint.paint.Bottom;
            evidence.PaintRegionCoversClient = paint.paint.Left == client.Left && paint.paint.Top == client.Top && paint.paint.Right == client.Right && paint.paint.Bottom == client.Bottom;
            if (!evidence.PaintRegionCoversClient) throw new InvalidOperationException("BeginPaint update rectangle does not cover the full client");
            byte[] pattern = BuildPatternBgr32(evidence.ClientWidth, evidence.ClientHeight, evidence.Generation);
            evidence.TopLeftMarker = DecodeMarkerBgr32(pattern, evidence.ClientWidth, evidence.ClientHeight, 8, 8); evidence.BottomRightMarker = DecodeMarkerBgr32(pattern, evidence.ClientWidth, evidence.ClientHeight, evidence.ClientWidth - 56, evidence.ClientHeight - 32);
            memory = CreateCompatibleDC(dc); if (memory == IntPtr.Zero) throw new InvalidOperationException(Failure("CreateCompatibleDC"));
            BITMAPINFO info = new BITMAPINFO { Size = 40, Width = evidence.ClientWidth, Height = -evidence.ClientHeight, Planes = 1, BitCount = 32 };
            IntPtr bits; bitmap = CreateDIBSection(dc, ref info, 0, out bits, IntPtr.Zero, 0); if (bitmap == IntPtr.Zero || bits == IntPtr.Zero) throw new InvalidOperationException(Failure("CreateDIBSection"));
            previous = SelectObject(memory, bitmap); if (previous == IntPtr.Zero || previous == new IntPtr(-1)) throw new InvalidOperationException(Failure("SelectObject"));
            Marshal.Copy(pattern, 0, bits, pattern.Length);
            evidence.BitBltAttempted = true; evidence.BitBltStartTick = Stopwatch.GetTimestamp(); evidence.BitBltReturned = BitBlt(dc, 0, 0, evidence.ClientWidth, evidence.ClientHeight, memory, 0, 0, 0x00CC0020); evidence.BitBltEndTick = Stopwatch.GetTimestamp();
            if (!evidence.BitBltReturned) { evidence.BitBltError = Marshal.GetLastWin32Error(); localErrors.Add("Target BitBlt failed; Win32=" + evidence.BitBltError); }
            evidence.GdiFlushAttempted = true; evidence.FlushStartTick = Stopwatch.GetTimestamp(); evidence.GdiFlushReturned = GdiFlush(); evidence.FlushEndTick = Stopwatch.GetTimestamp();
            if (!evidence.GdiFlushReturned) { evidence.GdiFlushError = Marshal.GetLastWin32Error(); localErrors.Add("Painting-thread GdiFlush failed; Win32=" + evidence.GdiFlushError); }
        }
        catch (Exception exception) { localErrors.Add(exception.ToString()); }
        finally
        {
            try { if (previous != IntPtr.Zero && previous != new IntPtr(-1) && memory != IntPtr.Zero) { IntPtr restored = SelectObject(memory, previous); evidence.SourceSelectionRestored = restored != IntPtr.Zero && restored != new IntPtr(-1); if (!evidence.SourceSelectionRestored) localCleanup.Add(Failure("Restore SelectObject")); } }
            catch (Exception exception) { localCleanup.Add("Restore SelectObject: " + exception); }
            try { if (bitmap != IntPtr.Zero) { evidence.BitmapDeleted = DeleteObject(bitmap); if (!evidence.BitmapDeleted) localCleanup.Add(Failure("DeleteObject DIB")); } }
            catch (Exception exception) { localCleanup.Add("DeleteObject DIB: " + exception); }
            try { if (memory != IntPtr.Zero) { evidence.MemoryDcDeleted = DeleteDC(memory); if (!evidence.MemoryDcDeleted) localCleanup.Add(Failure("DeleteDC memory")); } }
            catch (Exception exception) { localCleanup.Add("DeleteDC memory: " + exception); }
            try { if (evidence.BeginPaintSucceeded) { evidence.EndPaintAttempted = true; evidence.EndPaintReturned = EndPaint(hwnd, ref paint); evidence.EndPaintTick = Stopwatch.GetTimestamp(); if (!evidence.EndPaintReturned) { evidence.EndPaintError = Marshal.GetLastWin32Error(); localCleanup.Add("EndPaint failed; Win32=" + evidence.EndPaintError); } } }
            catch (Exception exception) { localCleanup.Add("EndPaint: " + exception); }
            evidence.CompleteTick = Stopwatch.GetTimestamp(); evidence.Errors = localErrors.ToArray(); evidence.CleanupErrors = localCleanup.ToArray();
            bool overflow; lock (gate) { overflow = paints.Count >= MaximumPaintEvents; if (overflow) rejectedPaints++; else paints.Add(evidence); }
            foreach (string error in localErrors) RecordError("Paint " + evidence.Generation + ": " + error, false); foreach (string error in localCleanup) RecordError("Paint " + evidence.Generation + ": " + error, true);
            if (overflow) RecordError("Paint event capacity exceeded; rejected=" + rejectedPaints, false);
            if (overflow || localErrors.Count != 0 || localCleanup.Count != 0) RequestClose(hwnd, "paint failure");
        }
    }
    public void Dispose()
    {
        IntPtr owned; uint threadId; bool alreadyExited;
        lock (gate) { if (disposed) return; disposeRequested = true; owned = window; threadId = uiThreadId; alreadyExited = uiExited; }
        try {
            if (!alreadyExited && !exited.IsSet && owned != IntPtr.Zero && IsWindow(owned)) {
                uint ownerProcess; uint ownerThread = GetWindowThreadProcessId(owned, out ownerProcess);
                if (ownerThread != threadId || ownerProcess != (uint)processId) RecordError("Dispose refused a window with changed process/thread ownership", true);
                else if (!exited.IsSet && !PostMessage(owned, 16, IntPtr.Zero, IntPtr.Zero)) RecordError(Failure("Dispose PostMessage WM_CLOSE"), true);
            }
            else if (!alreadyExited && !exited.IsSet && threadId != 0 && !PostThreadMessage(threadId, 18, IntPtr.Zero, IntPtr.Zero)) RecordError(Failure("Dispose PostThreadMessage WM_QUIT"), true);
        } catch (Exception exception) { RecordError("Dispose close request: " + exception, true); }
        if (Thread.CurrentThread == uiThread) { RecordError("Dispose called on control UI thread; close requested without waiting for itself", true); return; }
        if (!exited.Wait(5000)) RecordError("Native UI thread did not exit within 5000ms; no unrelated thread/process was terminated", true);
        bool joined = uiThread.Join(1000); if (!joined) RecordError("Native UI thread join exceeded 1000ms", true); lock (gate) disposed = uiExited && joined;
        // Retain managed synchronization state for repeat Dispose and post-close snapshots.
    }

    private delegate IntPtr WindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct WNDCLASSEX { public uint cbSize, style; public WindowProc lpfnWndProc; public int cbClsExtra, cbWndExtra; public IntPtr hInstance, hIcon, hCursor, hbrBackground; [MarshalAs(UnmanagedType.LPWStr)] public string lpszMenuName, lpszClassName; public IntPtr hIconSm; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT point; public uint lPrivate; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr hdc; public int erase; public RECT paint; public int restore, update; public long reserved0, reserved1, reserved2, reserved3; }
    [StructLayout(LayoutKind.Sequential)] private struct BITMAPINFO { public uint Size; public int Width, Height; public ushort Planes, BitCount; public uint Compression, SizeImage; public int XPels, YPels; public uint ClrUsed, ClrImportant, Color; }
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern ushort RegisterClassEx(ref WNDCLASSEX definition);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool UnregisterClass(string name, IntPtr instance);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern IntPtr CreateWindowEx(uint extendedStyle, string className, string title, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr parameter);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool UpdateWindow(IntPtr hwnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr DefWindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetMessage(out MSG message, IntPtr hwnd, uint min, uint max);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref MSG message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr DispatchMessage(ref MSG message);
    [DllImport("user32.dll")] private static extern void PostQuitMessage(int code);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool PostThreadMessage(uint threadId, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool SetProp(IntPtr hwnd, string name, IntPtr value);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool GetWindowRect(IntPtr hwnd, out RECT bounds);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool GetClientRect(IntPtr hwnd, out RECT bounds);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool InvalidateRect(IntPtr hwnd, IntPtr bounds, bool erase);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr BeginPaint(IntPtr hwnd, out PAINTSTRUCT paint);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool EndPaint(IntPtr hwnd, ref PAINTSTRUCT paint);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr LoadCursor(IntPtr instance, IntPtr cursor);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetClassName(IntPtr hwnd, StringBuilder value, int maximum);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetWindowLongPtr(IntPtr hwnd, int index);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateDIBSection(IntPtr dc, ref BITMAPINFO info, uint usage, out IntPtr bits, IntPtr section, uint offset);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool DeleteObject(IntPtr item);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool BitBlt(IntPtr target, int x, int y, int width, int height, IntPtr source, int sourceX, int sourceY, uint operation);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool GdiFlush();
}
