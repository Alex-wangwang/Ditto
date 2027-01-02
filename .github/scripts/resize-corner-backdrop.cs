// Isolated CI only. A fixed, borderless backdrop behind one explicitly supplied target.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class DittoResizeCornerBackdrop
{
    public const int ColorRgb = 0x60A0D0; // RGB(96,160,208), never black.
    public const uint ColorRef = 0xD0A060;
    public sealed class BoundsInfo
    {
        public int Left, Top, Width, Height;
        public int Right { get { return checked(Left + Width); } }
        public int Bottom { get { return checked(Top + Height); } }
        internal BoundsInfo Copy() { return (BoundsInfo)MemberwiseClone(); }
    }
    public sealed class PixelEvidence
    {
        public int X, Y;
        public long HitWindow;
        public uint ActualColorRef;
        public bool OutsideTarget, HitBackdrop, ExactColor;
        internal PixelEvidence Copy() { return (PixelEvidence)MemberwiseClone(); }
    }
    public sealed class PlacementEvidence
    {
        public long Tick, Target, Backdrop, NextWindowAfterTarget;
        public int TargetProcessId, TargetThreadId, BackdropProcessId, BackdropThreadId;
        public BoundsInfo TargetBounds, ActualBounds;
        public bool TargetIdentityMatches, TargetVisible, BackdropIdentityMatches, BoundsMatch, FullClient, NoChildren;
        public bool TargetTopmost, BackdropTopmost, SameTopmostBand, DirectlyBehindTarget, Passed;
        public long Style, ExtendedStyle;
        public PixelEvidence[] Pixels;
        public string[] Errors;
        internal PlacementEvidence Copy()
        {
            PlacementEvidence value = (PlacementEvidence)MemberwiseClone();
            value.TargetBounds = TargetBounds == null ? null : TargetBounds.Copy();
            value.ActualBounds = ActualBounds == null ? null : ActualBounds.Copy();
            value.Pixels = new PixelEvidence[Pixels.Length];
            for (int i = 0; i < Pixels.Length; ++i) value.Pixels[i] = Pixels[i].Copy();
            value.Errors = (string[])Errors.Clone(); return value;
        }
    }
    public sealed class BackdropEvidence
    {
        public string Kind, ClassName, ColorContract;
        public int ProcessId, UiThreadId, TargetProcessId, TargetThreadId, ColorRgb;
        public uint ColorRef;
        public long Handle, CreatedHandle, Target, Brush, ClockFrequency, CreatedTick, ClosedTick, PaintCount;
        public BoundsInfo Bounds;
        public bool ThreadStarted, UiReady, ThreadExited, ThreadJoined, DisposeRequested, Disposed;
        public bool WindowDestroyed, ClassRegistered, ClassUnregistered, BrushDeleted, EventsDisposed;
        public bool StopPosted, QuitPosted;
        public int NcRenderingPolicyHResult, RejectedErrors;
        public PlacementEvidence[] PlacementAttempts;
        public string[] Errors, CleanupErrors;
    }

    // Coordinates are physical screen pixels. All four margins around the initial
    // target outer rectangle must be at least two pixels, so exposure is observable.
    public static Session Start(int left, int top, int width, int height, IntPtr target)
    {
        if (IntPtr.Size != 8) throw new InvalidOperationException("Backdrop requires an x64 host");
        if (width < 5 || height < 5 || width > 16384 || height > 16384) throw new ArgumentOutOfRangeException("bounds");
        checked { int right = left + width; int bottom = top + height; }
        if (target == IntPtr.Zero) throw new ArgumentException("A target HWND is required", "target");
        Session result = new Session(left, top, width, height, target);
        try
        {
            result.thread.Start(); lock (result.gate) result.threadStarted = true;
            if (!result.ready.Wait(5000)) throw new TimeoutException("Backdrop startup exceeded 5000ms");
            BackdropEvidence evidence = result.SnapshotEvidence();
            if (!evidence.UiReady || evidence.ThreadExited || evidence.Handle == 0 || evidence.Errors.Length != 0 || evidence.CleanupErrors.Length != 0 || evidence.RejectedErrors != 0)
                throw new InvalidOperationException("Backdrop did not reach a verified ready state");
            return result;
        }
        catch (Exception exception)
        {
            result.Record("Startup: " + exception, false);
            result.Dispose();
            BackdropEvidence evidence = result.SnapshotEvidence();
            InvalidOperationException failure = new InvalidOperationException("Backdrop startup failed: " + String.Join(" | ", evidence.Errors) + " | cleanup: " + String.Join(" | ", evidence.CleanupErrors), exception);
            failure.Data["ResizeCornerBackdropEvidence"] = evidence;
            // An incomplete bounded shutdown must remain retryable and block later cases.
            failure.Data["ResizeCornerBackdropSession"] = result;
            throw failure;
        }
    }

    public sealed class Session : IDisposable
    {
        internal readonly object gate = new object();
        internal readonly ManualResetEventSlim ready = new ManualResetEventSlim(false);
        private readonly ManualResetEventSlim exited = new ManualResetEventSlim(false);
        internal readonly Thread thread;
        private readonly WindowProc callback;
        private readonly BoundsInfo bounds;
        private readonly IntPtr target;
        private readonly string className = "Ditto.ResizeCornerBackdrop." + Guid.NewGuid().ToString("N");
        private readonly List<string> errors = new List<string>(), cleanupErrors = new List<string>();
        private readonly List<PlacementEvidence> placements = new List<PlacementEvidence>();
        private readonly int processId;
        private IntPtr window, brush, module;
        private uint uiThreadId, targetProcessId, targetThreadId;
        private long createdHandle, createdTick, closedTick, paintCount;
        internal bool threadStarted;
        private bool uiReady, threadExited, threadJoined, disposeRequested, disposed, eventsDisposed;
        private bool windowDestroyed, classRegistered, classUnregistered, brushDeleted, stopPosted, quitPosted;
        private int ncPolicyHResult = Int32.MinValue, rejectedErrors;

        internal Session(int left, int top, int width, int height, IntPtr targetWindow)
        {
            bounds = new BoundsInfo { Left = left, Top = top, Width = width, Height = height }; target = targetWindow;
            using (Process process = Process.GetCurrentProcess()) processId = process.Id;
            callback = WndProc;
            thread = new Thread(UiMain); thread.IsBackground = true; thread.Name = "Isolated resize corner backdrop"; thread.SetApartmentState(ApartmentState.STA);
        }
        public IntPtr Handle { get { lock (gate) return window; } }
        public BoundsInfo Bounds { get { return bounds.Copy(); } }
        public int ColorRgb { get { return DittoResizeCornerBackdrop.ColorRgb; } }
        public BackdropEvidence Evidence { get { return SnapshotEvidence(); } }
        internal void Record(string message, bool cleanup)
        {
            lock (gate) { if (errors.Count + cleanupErrors.Count < 128) (cleanup ? cleanupErrors : errors).Add(message); else ++rejectedErrors; }
        }
        private static string Failure(string api) { return api + " failed; Win32=" + Marshal.GetLastWin32Error(); }
        private void CheckCancelled() { lock (gate) if (disposeRequested) throw new OperationCanceledException("Backdrop disposed during startup"); }
        public BackdropEvidence SnapshotEvidence()
        {
            lock (gate)
            {
                PlacementEvidence[] values = new PlacementEvidence[placements.Count]; for (int i = 0; i < values.Length; ++i) values[i] = placements[i].Copy();
                return new BackdropEvidence {
                    Kind = "isolated-fixed-color-resize-corner-backdrop", ClassName = className, ColorContract = "Opaque RGB(96,160,208); COLORREF 0xD0A060; no target, clipboard, input, or configuration mutation",
                    ProcessId = processId, UiThreadId = (int)uiThreadId, TargetProcessId = (int)targetProcessId, TargetThreadId = (int)targetThreadId,
                    ColorRgb = DittoResizeCornerBackdrop.ColorRgb, ColorRef = DittoResizeCornerBackdrop.ColorRef, Handle = window.ToInt64(), CreatedHandle = createdHandle, Target = target.ToInt64(), Brush = brush.ToInt64(),
                    ClockFrequency = Stopwatch.Frequency, CreatedTick = createdTick, ClosedTick = closedTick, PaintCount = paintCount, Bounds = bounds.Copy(),
                    ThreadStarted = threadStarted, UiReady = uiReady, ThreadExited = threadExited, ThreadJoined = threadJoined, DisposeRequested = disposeRequested, Disposed = disposed, EventsDisposed = eventsDisposed,
                    WindowDestroyed = windowDestroyed, ClassRegistered = classRegistered, ClassUnregistered = classUnregistered, BrushDeleted = brushDeleted, StopPosted = stopPosted, QuitPosted = quitPosted, NcRenderingPolicyHResult = ncPolicyHResult, RejectedErrors = rejectedErrors,
                    PlacementAttempts = values, Errors = errors.ToArray(), CleanupErrors = cleanupErrors.ToArray() };
            }
        }
        private void UiMain()
        {
            ushort atom = 0; IntPtr previousDpi = IntPtr.Zero;
            try
            {
                lock (gate) uiThreadId = GetCurrentThreadId();
                MSG ignored; PeekMessage(out ignored, IntPtr.Zero, 0, 0, 0); // Create the thread queue before cancellation can post WM_QUIT.
                CheckCancelled(); module = GetModuleHandle(null); if (module == IntPtr.Zero) throw new InvalidOperationException(Failure("GetModuleHandle"));
                previousDpi = SetThreadDpiAwarenessContext(new IntPtr(-4)); if (previousDpi == IntPtr.Zero) throw new InvalidOperationException(Failure("SetThreadDpiAwarenessContext"));
                if (!IsWindow(target) || !IsWindowVisible(target) || GetAncestor(target, 2) != target) throw new InvalidOperationException("Target is not a live visible top-level HWND");
                targetThreadId = GetWindowThreadProcessId(target, out targetProcessId); if (targetThreadId == 0 || targetProcessId == 0) throw new InvalidOperationException(Failure("Target identity"));
                RECT targetRect; if (!GetWindowRect(target, out targetRect)) throw new InvalidOperationException(Failure("Target GetWindowRect"));
                if (!ContainsWithMargin(bounds, targetRect)) throw new InvalidOperationException("Capture bounds must contain the initial target with at least two pixels on every side");
                bool topmost = (GetWindowLongPtr(target, -20).ToInt64() & 8) != 0;
                brush = CreateSolidBrush(ColorRef); if (brush == IntPtr.Zero) throw new InvalidOperationException(Failure("CreateSolidBrush"));
                // The private paint brush is not a class brush: UnregisterClass
                // deletes class brushes itself, while this Session owns DeleteObject.
                WNDCLASSEX definition = new WNDCLASSEX { cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX)), lpfnWndProc = callback, hInstance = module, lpszClassName = className };
                atom = RegisterClassEx(ref definition); if (atom == 0) throw new InvalidOperationException(Failure("RegisterClassEx")); lock (gate) classRegistered = true;
                CheckCancelled();
                IntPtr created = CreateWindowEx(0x08000080u | (topmost ? 8u : 0u), className, "Isolated resize corner backdrop", 0x80000000u, bounds.Left, bounds.Top, bounds.Width, bounds.Height, IntPtr.Zero, IntPtr.Zero, module, IntPtr.Zero);
                if (created == IntPtr.Zero) throw new InvalidOperationException(Failure("CreateWindowEx"));
                lock (gate) { window = created; createdHandle = created.ToInt64(); createdTick = Stopwatch.GetTimestamp(); }
                CheckCancelled();
                int disabled = 1; int hr = DwmSetWindowAttribute(created, 2, ref disabled, 4); lock (gate) ncPolicyHResult = hr;
                if (hr < 0) throw new InvalidOperationException("DwmSetWindowAttribute NCRendering disabled failed; HRESULT=" + hr);
                if (!SetWindowPos(created, target, bounds.Left, bounds.Top, bounds.Width, bounds.Height, 0x0010u | 0x0040u)) throw new InvalidOperationException(Failure("SetWindowPos behind target"));
                if (!UpdateWindow(created)) throw new InvalidOperationException(Failure("UpdateWindow backdrop"));
                Stopwatch wait = Stopwatch.StartNew(); int consecutive = 0;
                do
                {
                    CheckCancelled(); PlacementEvidence placement = VerifyPlacement();
                    lock (gate) placements.Add(placement);
                    consecutive = placement.Passed ? consecutive + 1 : 0;
                    if (consecutive == 2) break;
                    Thread.Sleep(25);
                } while (wait.ElapsedMilliseconds < 2000);
                if (consecutive != 2) throw new InvalidOperationException("Backdrop identity/Z-order/exposed pixels failed to stabilize within 2000ms");
                CheckCancelled(); lock (gate) uiReady = true; ready.Set();
                MSG message; int result;
                while ((result = GetMessage(out message, IntPtr.Zero, 0, 0)) > 0) { TranslateMessage(ref message); DispatchMessage(ref message); }
                if (result < 0) Record(Failure("GetMessage"), false);
            }
            catch (Exception exception) { Record("UI thread: " + exception, false); }
            finally
            {
                bool safeToDeleteBrush = atom == 0;
                try
                {
                    IntPtr owned; lock (gate) owned = window;
                    if (owned != IntPtr.Zero && IsWindow(owned))
                    {
                        if (!OwnsWindow(owned)) Record("Final HWND identity changed; did not destroy an unknown window", true);
                        else if (!DestroyWindow(owned)) Record(Failure("Final DestroyWindow"), true);
                    }
                }
                catch (Exception exception) { Record("Final DestroyWindow: " + exception, true); }
                try
                {
                    if (atom != 0)
                    {
                        bool removed = UnregisterClass(className, module); lock (gate) classUnregistered = removed;
                        safeToDeleteBrush = removed; if (!removed) Record(Failure("UnregisterClass"), true);
                    }
                }
                catch (Exception exception) { Record("UnregisterClass: " + exception, true); }
                try
                {
                    if (brush != IntPtr.Zero && safeToDeleteBrush)
                    {
                        bool deleted = DeleteObject(brush); lock (gate) { brushDeleted = deleted; if (deleted) brush = IntPtr.Zero; }
                        if (!deleted) Record(Failure("DeleteObject brush"), true);
                    }
                    else if (brush != IntPtr.Zero) Record("Retained brush because its window class is still registered", true);
                }
                catch (Exception exception) { Record("DeleteObject brush: " + exception, true); }
                try { if (previousDpi != IntPtr.Zero && SetThreadDpiAwarenessContext(previousDpi) == IntPtr.Zero) Record(Failure("Restore thread DPI context"), true); }
                catch (Exception exception) { Record("Restore thread DPI context: " + exception, true); }
                lock (gate) { threadExited = true; closedTick = Stopwatch.GetTimestamp(); } ready.Set(); exited.Set();
            }
        }
        private static bool ContainsWithMargin(BoundsInfo area, RECT rect)
        {
            return rect.Right > rect.Left && rect.Bottom > rect.Top && (long)rect.Left - area.Left >= 2 && (long)rect.Top - area.Top >= 2 && (long)area.Right - rect.Right >= 2 && (long)area.Bottom - rect.Bottom >= 2;
        }
        private static BoundsInfo ToBounds(RECT rect) { return new BoundsInfo { Left = rect.Left, Top = rect.Top, Width = checked(rect.Right - rect.Left), Height = checked(rect.Bottom - rect.Top) }; }
        private bool OwnsWindow(IntPtr hwnd)
        {
            uint pid; uint tid = GetWindowThreadProcessId(hwnd, out pid);
            StringBuilder name = new StringBuilder(256);
            return tid == uiThreadId && pid == processId && GetClassName(hwnd, name, name.Capacity) != 0 && name.ToString() == className;
        }
        private PlacementEvidence VerifyPlacement()
        {
            PlacementEvidence value = new PlacementEvidence { Tick = Stopwatch.GetTimestamp(), Target = target.ToInt64(), Pixels = new PixelEvidence[0], Errors = new string[0] };
            List<string> problems = new List<string>(); List<PixelEvidence> pixels = new List<PixelEvidence>(); IntPtr dc = IntPtr.Zero;
            try
            {
                IntPtr owned; lock (gate) owned = window; value.Backdrop = owned.ToInt64();
                uint pid; uint tid = GetWindowThreadProcessId(target, out pid); value.TargetProcessId = (int)pid; value.TargetThreadId = (int)tid;
                value.TargetIdentityMatches = IsWindow(target) && tid == targetThreadId && pid == targetProcessId;
                value.TargetVisible = IsWindowVisible(target);
                tid = GetWindowThreadProcessId(owned, out pid); value.BackdropProcessId = (int)pid; value.BackdropThreadId = (int)tid;
                value.BackdropIdentityMatches = IsWindow(owned) && OwnsWindow(owned);
                RECT actual, client, targetRect;
                if (!GetWindowRect(owned, out actual) || !GetClientRect(owned, out client) || !GetWindowRect(target, out targetRect)) throw new InvalidOperationException(Failure("Verify geometry"));
                value.ActualBounds = ToBounds(actual); value.TargetBounds = ToBounds(targetRect);
                value.BoundsMatch = actual.Left == bounds.Left && actual.Top == bounds.Top && actual.Right == bounds.Right && actual.Bottom == bounds.Bottom;
                value.FullClient = client.Left == 0 && client.Top == 0 && client.Right == bounds.Width && client.Bottom == bounds.Height;
                value.NoChildren = GetWindow(owned, 5) == IntPtr.Zero;
                value.Style = GetWindowLongPtr(owned, -16).ToInt64(); value.ExtendedStyle = GetWindowLongPtr(owned, -20).ToInt64();
                value.TargetTopmost = (GetWindowLongPtr(target, -20).ToInt64() & 8) != 0; value.BackdropTopmost = (value.ExtendedStyle & 8) != 0; value.SameTopmostBand = value.TargetTopmost == value.BackdropTopmost;
                value.NextWindowAfterTarget = GetWindow(target, 2).ToInt64(); value.DirectlyBehindTarget = value.NextWindowAfterTarget == owned.ToInt64();
                dc = GetDC(IntPtr.Zero); if (dc == IntPtr.Zero) throw new InvalidOperationException(Failure("GetDC desktop"));
                int[] xs = { bounds.Left + 1, bounds.Left + bounds.Width / 2, bounds.Right - 2 }; int[] ys = { bounds.Top + 1, bounds.Top + bounds.Height / 2, bounds.Bottom - 2 };
                for (int y = 0; y < 3; ++y) for (int x = 0; x < 3; ++x)
                {
                    if (x == 1 && y == 1) continue;
                    PixelEvidence pixel = new PixelEvidence { X = xs[x], Y = ys[y] };
                    pixel.OutsideTarget = pixel.X < targetRect.Left || pixel.X >= targetRect.Right || pixel.Y < targetRect.Top || pixel.Y >= targetRect.Bottom;
                    pixel.HitWindow = WindowFromPoint(new POINT { X = pixel.X, Y = pixel.Y }).ToInt64(); pixel.HitBackdrop = pixel.HitWindow == owned.ToInt64();
                    pixel.ActualColorRef = GetPixel(dc, pixel.X, pixel.Y); pixel.ExactColor = pixel.ActualColorRef == ColorRef; pixels.Add(pixel);
                }
                bool validPixels = pixels.Count == 8; foreach (PixelEvidence pixel in pixels) validPixels &= pixel.OutsideTarget && pixel.HitBackdrop && pixel.ExactColor;
                bool styles = (value.Style & 0x80C40000L) == 0x80000000L && (value.ExtendedStyle & 0x08000080L) == 0x08000080L;
                value.Passed = value.TargetIdentityMatches && value.TargetVisible && value.BackdropIdentityMatches && value.BoundsMatch && value.FullClient && value.NoChildren && value.SameTopmostBand && value.DirectlyBehindTarget && styles && validPixels;
            }
            catch (Exception exception) { problems.Add(exception.ToString()); value.Passed = false; }
            finally
            {
                try { if (dc != IntPtr.Zero && ReleaseDC(IntPtr.Zero, dc) == 0) { problems.Add(Failure("ReleaseDC desktop")); value.Passed = false; } }
                catch (Exception exception) { problems.Add("ReleaseDC desktop: " + exception); value.Passed = false; }
                value.Pixels = pixels.ToArray(); value.Errors = problems.ToArray();
            }
            return value;
        }
        private IntPtr WndProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam)
        {
            try
            {
                switch (message)
                {
                    case 131: case 133: return IntPtr.Zero; // Full client; no native frame.
                    case 132: return new IntPtr(1);
                    case 33: return new IntPtr(4); // MA_NOACTIVATEANDEAT.
                    case 20: return new IntPtr(1);
                    case 15: Paint(hwnd); return IntPtr.Zero;
                    case 16: if (!DestroyWindow(hwnd)) { Record(Failure("WM_CLOSE DestroyWindow"), true); PostQuitMessage(0); } return IntPtr.Zero;
                    case 2: PostQuitMessage(0); return IntPtr.Zero;
                    case 130: lock (gate) { windowDestroyed = true; if (window == hwnd) window = IntPtr.Zero; } break;
                }
                return DefWindowProc(hwnd, message, wParam, lParam);
            }
            catch (Exception exception) { Record("WndProc " + message + ": " + exception, false); RequestStop(); return IntPtr.Zero; }
        }
        private void Paint(IntPtr hwnd)
        {
            PAINTSTRUCT paint = new PAINTSTRUCT(); bool begun = false, failed = false;
            try
            {
                IntPtr dc = BeginPaint(hwnd, out paint); begun = dc != IntPtr.Zero; if (!begun) throw new InvalidOperationException(Failure("BeginPaint"));
                RECT client; if (!GetClientRect(hwnd, out client)) throw new InvalidOperationException(Failure("Paint GetClientRect"));
                if (FillRect(dc, ref client, brush) == 0) throw new InvalidOperationException(Failure("FillRect"));
                if (!GdiFlush()) throw new InvalidOperationException(Failure("Painting-thread GdiFlush"));
                lock (gate) ++paintCount;
            }
            catch (Exception exception) { failed = true; Record("Paint: " + exception, false); }
            finally
            {
                try { if (begun && !EndPaint(hwnd, ref paint)) { failed = true; Record(Failure("EndPaint"), true); } }
                catch (Exception exception) { failed = true; Record("EndPaint: " + exception, true); }
            }
            if (failed) RequestStop();
        }
        private void RequestStop()
        {
            IntPtr owned; uint tid; lock (gate) { if (threadExited) return; disposeRequested = true; owned = window; tid = uiThreadId; }
            try
            {
                if (owned != IntPtr.Zero && IsWindow(owned))
                {
                    if (!OwnsWindow(owned)) Record("Stop HWND identity changed; did not message an unknown window", true);
                    else { bool posted = PostMessage(owned, 16, IntPtr.Zero, IntPtr.Zero); lock (gate) stopPosted |= posted; if (!posted) Record(Failure("PostMessage WM_CLOSE"), true); }
                }
            }
            catch (Exception exception) { Record("PostMessage WM_CLOSE: " + exception, true); }
            try { if (tid != 0) { bool posted = PostThreadMessage(tid, 18, IntPtr.Zero, IntPtr.Zero); lock (gate) quitPosted |= posted; if (!posted) Record(Failure("PostThreadMessage WM_QUIT"), true); } }
            catch (Exception exception) { Record("PostThreadMessage WM_QUIT: " + exception, true); }
        }
        public void Dispose()
        {
            bool started; lock (gate) { if (disposed) return; disposeRequested = true; started = threadStarted; }
            if (started) RequestStop();
            if (Thread.CurrentThread == thread) return; // The hosting caller must perform the eventual bounded join.
            bool joined = !started;
            if (started)
            {
                try { if (!exited.Wait(3000)) Record("UI exit signal timed out after 3000ms", true); } catch (Exception exception) { Record("Exit wait: " + exception, true); }
                try { joined = thread.Join(1000); if (!joined) Record("UI thread join timed out after 1000ms", true); } catch (Exception exception) { Record("UI join: " + exception, true); }
            }
            lock (gate) { threadJoined = joined; if (!started) threadExited = true; }
            if (!joined) return;
            bool eventCleanup = true;
            try { ready.Dispose(); } catch (Exception exception) { eventCleanup = false; Record("Dispose ready event: " + exception, true); }
            try { exited.Dispose(); } catch (Exception exception) { eventCleanup = false; Record("Dispose exited event: " + exception, true); }
            lock (gate) { eventsDisposed = eventCleanup; disposed = eventCleanup; }
        }
    }

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public UIntPtr wParam; public IntPtr lParam; public uint time; public POINT point; public uint lPrivate; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr dc; public int erase; public RECT paint; public int restore, update; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] reserved; }
    [UnmanagedFunctionPointer(CallingConvention.Winapi)] private delegate IntPtr WindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct WNDCLASSEX { public uint cbSize, style; public WindowProc lpfnWndProc; public int cbClsExtra, cbWndExtra; public IntPtr hInstance, hIcon, hCursor, hbrBackground; public string lpszMenuName, lpszClassName; public IntPtr hIconSm; }
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern ushort RegisterClassEx(ref WNDCLASSEX definition);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool UnregisterClass(string name, IntPtr module);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern IntPtr CreateWindowEx(uint extended, string className, string title, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr module, IntPtr parameter);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetClassName(IntPtr hwnd, StringBuilder value, int length);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)] private static extern IntPtr GetWindowLongPtr(IntPtr hwnd, int index);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool GetClientRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool UpdateWindow(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, uint attribute, ref int value, uint size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool PeekMessage(out MSG message, IntPtr hwnd, uint minimum, uint maximum, uint remove);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern int GetMessage(out MSG message, IntPtr hwnd, uint minimum, uint maximum);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref MSG message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr DispatchMessage(ref MSG message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr DefWindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern void PostQuitMessage(int code);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool PostThreadMessage(uint threadId, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr BeginPaint(IntPtr hwnd, out PAINTSTRUCT paint);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool EndPaint(IntPtr hwnd, ref PAINTSTRUCT paint);
    [DllImport("user32.dll", SetLastError = true)] private static extern int FillRect(IntPtr dc, ref RECT rect, IntPtr brush);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll", SetLastError = true)] private static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern uint GetPixel(IntPtr dc, int x, int y);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateSolidBrush(uint color);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool DeleteObject(IntPtr handle);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool GdiFlush();
}
