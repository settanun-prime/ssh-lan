// The parts of the windows that are drawn many times over: a device on the map, a cable, a moving dot, an animation.
// The same code in PowerShell took about ten times as long and had to be compiled again at every start, on the window's own thread.
// Built by app.ps1 with the compiler that ships with Windows, so only C# 5 here.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Management.Automation;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

public static class SshLanWindowIdentity {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    public const int WM_SETICON = 0x0080;
}

// a device that is on the canvas: its box, and the "port open for a while" line when it has one
public sealed class SshLanBox {
    public Border Box; public TextBlock TempText; public FrameworkElement TempBadge;
}

public static class SshLanDraw {
    public static MouseEventHandler Enter, Leave;
    public static MouseButtonEventHandler Click;
    public static IDictionary Glyphs, Kinds, Colors;

    static readonly Dictionary<string, SolidColorBrush> brushes = new Dictionary<string, SolidColorBrush>();
    static readonly Dictionary<string, DoubleCollection> dashes = new Dictionary<string, DoubleCollection>();
    static readonly FontFamily icons = new FontFamily("Segoe MDL2 Assets");
    static readonly IEasingFunction ease = MakeEase();
    static IEasingFunction MakeEase() { var e = new ExponentialEase { EasingMode = EasingMode.EaseOut, Exponent = 6 }; e.Freeze(); return e; }

    // each colour is made once and frozen, which also lets the drawing thread use it without asking
    public static SolidColorBrush Brush(string hex) {
        SolidColorBrush b;
        lock (brushes) {
            if (!brushes.TryGetValue(hex, out b)) { b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex)); b.Freeze(); brushes[hex] = b; }
        }
        return b;
    }
    public static DoubleCollection Dash(string text) {
        DoubleCollection d;
        lock (dashes) { if (!dashes.TryGetValue(text, out d)) { d = DoubleCollection.Parse(text); d.Freeze(); dashes[text] = d; } }
        return d;
    }

    // a value out of what PowerShell hands over: a hashtable or an object with properties
    static object Get(object o, string name) {
        if (o == null) return null;
        var ps = o as PSObject; object v = null;
        var d = (ps != null ? ps.BaseObject : o) as IDictionary;
        if (d != null) v = d[name];
        else { var p = PSObject.AsPSObject(o).Properties[name]; if (p != null) v = p.Value; }
        ps = v as PSObject;
        return ps != null && !(ps.BaseObject is PSCustomObject) ? ps.BaseObject : v;
    }
    static string Str(object o, string name) { var v = Get(o, name); return v == null ? "" : LanguagePrimitives.ConvertTo<string>(v); }
    static bool Yes(object o, string name) { return LanguagePrimitives.IsTrue(Get(o, name)); }
    static double Num(object o, string name) { var v = Get(o, name); return v == null ? 0 : LanguagePrimitives.ConvertTo<double>(v); }
    static string Look(IDictionary d, string key) { var v = d == null || !d.Contains(key) ? null : d[key]; return v == null ? "" : v.ToString(); }
    static IEnumerable Items(object o, string name) { var v = Get(o, name); if (v == null) return new object[0]; return v is string || !(v is IEnumerable) ? new object[] { v } : (IEnumerable)v; }

    public static string Age(DateTime when) {
        int m = (int)Math.Round((DateTime.Now - when).TotalMinutes);
        if (m < 2) return "เมื่อสักครู่";
        if (m < 60) return m + " นาทีก่อน";
        if (m < 1440) return (int)Math.Round(m / 60.0) + " ชม. ก่อน";
        return (int)Math.Round(m / 1440.0) + " วันก่อน";
    }
    public static string Left(DateTime expires) {
        var left = expires - DateTime.Now;
        if (left.TotalSeconds < 60) return "0 ชม. 0 นาที";
        return (int)Math.Floor(left.TotalHours) + " ชม. " + left.Minutes + " นาที";
    }

    // .NET has to stop every thread for a moment to tidy up memory, and a thread that is waiting for the disk to bring in a piece of .NET or
    // WPF it has not used yet cannot be stopped until the disk is done. After a fresh start of Windows that was a freeze of 0.3 to 1.5 s, several
    // times over. So Windows is asked to bring in those files whole, in the background, where nothing has to wait for it. The fonts as well: each
    // letter not seen before is a wait of its own
    [StructLayout(LayoutKind.Sequential)] struct Piece { public IntPtr At; public UIntPtr Size; }
    [DllImport("kernel32.dll")] static extern bool PrefetchVirtualMemory(IntPtr process, UIntPtr count, Piece[] pieces, uint flags);
    public static void ReadAhead() {
        var t = new System.Threading.Thread(delegate() {
            try {
                var some = new byte[65536]; string fonts = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
                foreach (var font in new[] { "LeelawUI.ttf", "LeelaUIb.ttf", "segoeui.ttf", "seguisb.ttf", "segmdl2.ttf", "consola.ttf" })
                    try { using (var f = System.IO.File.OpenRead(System.IO.Path.Combine(fonts, font))) while (f.Read(some, 0, some.Length) > 0) { } } catch { }
                var done = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase); var clock = System.Diagnostics.Stopwatch.StartNew();
                while (clock.ElapsedMilliseconds < 8000) {
                    using (var me = System.Diagnostics.Process.GetCurrentProcess())
                        foreach (System.Diagnostics.ProcessModule m in me.Modules) {
                            string file = m.FileName; if (done.ContainsKey(file)) continue; done[file] = true;
                            if (file.IndexOf("\\assembly\\", StringComparison.OrdinalIgnoreCase) < 0 && file.IndexOf("\\Microsoft.NET\\", StringComparison.OrdinalIgnoreCase) < 0) continue;
                            PrefetchVirtualMemory(me.Handle, (UIntPtr)1, new[] { new Piece { At = m.BaseAddress, Size = (UIntPtr)(uint)m.ModuleMemorySize } }, 0);
                        }
                    System.Threading.Thread.Sleep(200);
                }
            } catch { }   // not there before Windows 8: then it starts as it always did
        });
        t.IsBackground = true; t.Start();
    }

    // What a window draws with is loaded the first time it is used: fonts, the text engine, animations. After a fresh start of Windows that
    // was a freeze of half a second to two, just as the first machines came up. So it is all used once, on a picture nobody sees and on a
    // thread of its own, while the window is still being made
    public static volatile bool FontsRead; public static System.Threading.Thread Loader; public static readonly List<string> Marks = new List<string>(); static void Mark(string w) { lock (Marks) Marks.Add(System.Diagnostics.Stopwatch.GetTimestamp() + " " + w); }
    public static void ReadFonts(string table) {
        var t = new System.Threading.Thread(delegate() {
            try {
                var canvas = new Canvas { Width = 700, Height = 400, Background = Brushes.Black }; int n = 0;
                foreach (var family in new[] { new FontFamily("Leelawadee UI, Segoe UI"), icons, mono })
                    foreach (var words in new[] { "\u0E2D\u0E34\u0E19\u0E40\u0E17\u0E2D\u0E23\u0E4C\u0E40\u0E19\u0E47\u0E15 aA1 192.0.2.1", "a-machine-with-a-long-name", "\uE774" })
                        foreach (var wrap in new[] { TextWrapping.NoWrap, TextWrapping.Wrap }) {
                            var text = new TextBlock { Text = words, FontFamily = family, FontSize = 12, FontWeight = n % 2 == 0 ? FontWeights.Normal : FontWeights.SemiBold, Foreground = Brushes.White, TextWrapping = wrap, TextTrimming = TextTrimming.CharacterEllipsis };
                            var move = new TranslateTransform();
                            var box = new Border { Width = 80, Height = 60, CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), BorderBrush = Brushes.Gray, Background = Brushes.Black, Child = text, RenderTransform = move };
                            Canvas.SetLeft(box, n % 7 * 90); Canvas.SetTop(box, n / 7 * 70); canvas.Children.Add(box); n++;
                            Move(box, UIElement.OpacityProperty, 0, 1, 100, 0, 0); Move(move, TranslateTransform.YProperty, 8, 0, 100, 0, 0);
                        }
                canvas.Children.Add(new Line { X2 = 90, Y2 = 90, Stroke = Brushes.White, StrokeThickness = 2, StrokeDashArray = new DoubleCollection(new double[] { 4, 3 }) });
                canvas.Children.Add(new Ellipse { Width = 9, Height = 9, Fill = Brushes.White, Stroke = Brushes.Black, CacheMode = new BitmapCache(2) });
                foreach (var style in new[] { "wired", "ssh" })
                    Edge(canvas, new Hashtable { { "Style", style }, { "Dir", "out" }, { "X2", 9 }, { "Y2", 9 }, { "Points", new object[] { new object[] { 0, 0 }, new object[] { 9, 9 } } } }, "#8F9BB3", "4,3", 1, 0, true);
                Node(canvas, new Hashtable { { "Key", "x" }, { "Name", "x" }, { "Label", "x" }, { "Ip", "192.0.2.1" }, { "Kind", "computer" }, { "Color", "gray" }, { "InLan", true }, { "Online", true }, { "Paired", true }, { "TsIps", new object[0] } },
                    new Hashtable { { "X", 0 }, { "Y", 0 }, { "W", 120 }, { "H", 90 } }, 0, true, false, true, double.NaN, double.NaN);
                canvas.Children.Add((UIElement)Row("x", "192.0.2.1", "#4ADE80", null, true)[0]);
                var typed = new TextBox { Text = "1" }; canvas.Children.Add(typed);
                var size = new Size(700, 400); canvas.Measure(size); canvas.Arrange(new Rect(size)); typed.Text = "192.0.2.1"; canvas.UpdateLayout();
                // one small picture after another: while one is made nothing else of WPF can draw, and all of it in one go was a freeze of up to 0.2 s
                foreach (UIElement one in canvas.Children) { new System.Windows.Media.Imaging.RenderTargetBitmap(90, 90, 96, 96, PixelFormats.Pbgra32).Render(one); System.Threading.Thread.Sleep(2); }
                var spare = new TranslateTransform(); Forever(spare, TranslateTransform.XProperty, new DoubleAnimation(0, 1, TimeSpan.FromSeconds(1))); Nudge(spare); End(spare);
            } catch { }
            FontsRead = true; Mark("fonts");
            // the table of machines, once the start is over: the first one that is opened loads 0.3 to 1 s of Windows' own code for tables
            try {
                System.Threading.Thread.Sleep(4000);
                Mark("parse"); var grid = (DataGrid)System.Windows.Markup.XamlReader.Parse(table); var rows = new List<object>();
                for (int i = 0; i < 40; i++) { var row = new PSObject(); foreach (var name in new[] { "Dot", "Name", "Ip", "Mac", "Os", "Services", "Alias", "Note", "Evidence" }) row.Properties.Add(new PSNoteProperty(name, name == "Dot" ? "#4ADE80" : "x")); rows.Add(row); }
                Mark("parsed"); grid.ItemsSource = rows; grid.Measure(new Size(700, 300)); Mark("measured"); grid.Arrange(new Rect(0, 0, 700, 300)); grid.UpdateLayout(); Mark("laid out");
                new System.Windows.Media.Imaging.RenderTargetBitmap(90, 90, 96, 96, PixelFormats.Pbgra32).Render(grid);
            } catch { }
            settled = true;
            Mark("drawn"); System.Windows.Threading.Dispatcher.CurrentDispatcher.InvokeShutdown();
        });
        Loader = t; t.SetApartmentState(System.Threading.ApartmentState.STA); t.IsBackground = true; t.Priority = System.Threading.ThreadPriority.BelowNormal; t.Start();
    }

    public static TextBlock Text(string text, double size, string color, bool bold, bool glyph) {
        var t = new TextBlock { Text = text, FontSize = size, Foreground = Brush(color), TextTrimming = TextTrimming.CharacterEllipsis };
        if (bold) t.FontWeight = FontWeights.SemiBold;
        if (glyph) t.FontFamily = icons;
        return t;
    }

    // one row of the device record: its name, a coloured dot when there is one, the value. Answers the row, the box the value is in, and the value
    static readonly FontFamily mono = new FontFamily("Consolas, Leelawadee UI");
    public static object[] Row(string name, string value, string dot, string color, bool fixedWidth) {
        var g = new Grid { Margin = new Thickness(0, 0, 0, 7) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) }); g.ColumnDefinitions.Add(new ColumnDefinition()); g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(26) });
        var k = Text(name, 12, "#8F9BB3", false, false); k.TextWrapping = TextWrapping.Wrap; k.TextTrimming = TextTrimming.None; k.Margin = new Thickness(0, 1, 10, 0); g.Children.Add(k);
        var line = new StackPanel { Orientation = Orientation.Horizontal };
        if (!string.IsNullOrEmpty(dot)) line.Children.Add(Dot(8, dot, HorizontalAlignment.Left, VerticalAlignment.Top, new Thickness(0, 6, 8, 0)));
        var v = Text(string.IsNullOrEmpty(value) ? "ไม่ทราบ" : value, 13, string.IsNullOrEmpty(value) ? "#6B7487" : string.IsNullOrEmpty(color) ? "#E4E9F2" : color, false, false);
        v.TextWrapping = TextWrapping.Wrap; v.TextTrimming = TextTrimming.None; v.MaxWidth = string.IsNullOrEmpty(dot) ? 210 : 194; if (fixedWidth) v.FontFamily = mono;
        line.Children.Add(v);
        return new object[] { g, line, v };
    }

    // one property animation. times: 0 = once, otherwise it swings there and back that many times and stops
    public static void Move(IAnimatable target, DependencyProperty property, double? from, double to, int ms, int begin, int times) {
        var a = new DoubleAnimation { From = from, To = to, Duration = TimeSpan.FromMilliseconds(ms), BeginTime = TimeSpan.FromMilliseconds(begin) };
        if (times == 0) a.EasingFunction = ease;
        else { a.AutoReverse = true; a.RepeatBehavior = new RepeatBehavior(times); }
        target.BeginAnimation(property, a);
    }
    // animations with no end. Taking one off its element does not stop its clock: WPF keeps drawing 60 pictures a second for it, seen
    // or not, until the memory is tidied up, and everything else in the window waits behind that (48 ms a click, half a second at worst,
    // measured). So their clocks are kept here and ended by hand
    static readonly System.Runtime.CompilerServices.ConditionalWeakTable<TranslateTransform, List<AnimationClock>> running = new System.Runtime.CompilerServices.ConditionalWeakTable<TranslateTransform, List<AnimationClock>>();
    static void Forever(TranslateTransform on, DependencyProperty property, AnimationTimeline a) {
        a.RepeatBehavior = RepeatBehavior.Forever;
        var clock = a.CreateClock(); running.GetOrCreateValue(on).Add(clock); on.ApplyAnimationClock(property, clock);
    }
    static void End(TranslateTransform on) {
        List<AnimationClock> clocks; if (!running.TryGetValue(on, out clocks)) return;
        on.ApplyAnimationClock(TranslateTransform.XProperty, null); on.ApplyAnimationClock(TranslateTransform.YProperty, null);
        foreach (var c in clocks) { if (c.Controller != null) { c.Controller.Stop(); c.Controller.Remove(); } }
        running.Remove(on);
    }

    // a light that slides along a thin line for as long as something is being worked on
    public static void Slide(TranslateTransform light, double from, double to, double seconds) {
        List<AnimationClock> was; if (running.TryGetValue(light, out was)) End(light); else { sliding.Add(light); if (sliding.Count == 1) KeepPace(light.Dispatcher); }
        Forever(light, TranslateTransform.XProperty, new DoubleAnimation(from, to, TimeSpan.FromSeconds(seconds)) { EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut } });
        Pace();
    }
    public static void StopSlide(TranslateTransform light, double rest) {
        List<AnimationClock> was; if (running.TryGetValue(light, out was)) { End(light); sliding.Remove(light); if (sliding.Count == 0) LetGo(); Pace(); }
        light.X = rest;
    }

    public static void Put(Canvas canvas, UIElement el, double x, double y, int z) {
        Canvas.SetLeft(el, x); Canvas.SetTop(el, y); Panel.SetZIndex(el, z);
        canvas.Children.Add(el);
    }

    public static string EdgeColor(object node, bool chosen) { return chosen ? "#F5C451" : Str(node, "Color") == "red" ? "#7F2D33" : "#2A3348"; }

    // --- a device: icon, name, address, audit dot, online dot. Tiles in the group view are smaller, rows of the Tailscale list smaller still ---
    public static SshLanBox Node(Canvas canvas, object n, object place, int begin, bool intro, bool chosen, bool motion, double oldX, double oldY) {
        double w = Num(place, "W"), h = Num(place, "H"), x = Num(place, "X"), y = Num(place, "Y");
        bool small = Yes(place, "Small"), tile = Yes(place, "Tile"), online = Yes(n, "Online"), inLan = Yes(n, "InLan");
        string color = Str(n, "Color");
        var made = new SshLanBox();
        var b = new Border {
            Width = w, Height = h, CornerRadius = new CornerRadius(small ? 8 : 12), Background = Brush(Yes(n, "IsSelf") ? "#1C2540" : "#151C2C"),
            BorderThickness = new Thickness(1), BorderBrush = Brush(EdgeColor(n, chosen)), Cursor = Cursors.Hand, Tag = Str(n, "Key")
        };
        var grid = small ? Row(n, online) : Face(n, w, tile);
        // the audit result in the corner. In the Tailscale list the dot is the machine's state in the tailnet: it was never audited from here
        string dotColor = inLan ? Look(Colors, color) : online ? "#4ADE80" : "#4B5568";
        var dot = Dot(10, dotColor == "" ? "#8F9BB3" : dotColor, HorizontalAlignment.Right, small ? VerticalAlignment.Center : VerticalAlignment.Top, small ? new Thickness(0, 0, 8, 0) : new Thickness(0, 6, 6, 0));
        grid.Children.Add(dot);
        if (!small) {
            grid.Children.Add(Dot(7, online ? "#4ADE80" : "#4B5568", HorizontalAlignment.Left, VerticalAlignment.Top, new Thickness(7, 7, 0, 0)));
            if (Yes(n, "Paired")) {
                var k = Text("\uE8D7", 10, "#4ADE80", false, true);
                k.HorizontalAlignment = HorizontalAlignment.Left; k.VerticalAlignment = tile ? VerticalAlignment.Top : VerticalAlignment.Bottom;
                k.Margin = tile ? new Thickness(18, 4, 0, 0) : new Thickness(7, 0, 0, 6);
                k.ToolTip = "จับคู่ SSH แล้ว (" + Str(n, "Alias") + ")";
                grid.Children.Add(k);
            }
            string ts = ""; foreach (var ip in Items(n, "TsIps")) { if (ip != null) { ts = ip.ToString(); break; } }
            // purple = on the tailnet (membership), left of the audit dot and never over the address
            if (ts != "" && inLan) {
                var m = Text("TS", 9, "#C4B5FD", true, false);
                m.HorizontalAlignment = HorizontalAlignment.Right; m.VerticalAlignment = VerticalAlignment.Top; m.Margin = new Thickness(0, 4, 18, 0);
                m.ToolTip = "มี Tailscale (" + ts + ") · ไม่ได้แปลว่าเข้าทุกบริการได้ ดูพอร์ตในแผงข้าง";
                grid.Children.Add(m);
            }
            Badge(made, n, w, grid);
        }
        b.Child = grid;
        double full = online ? 1 : 0.5;
        b.Opacity = full;
        var tr = new TranslateTransform(); b.RenderTransform = tr;
        bool slide = motion && !intro && !double.IsNaN(oldX) && (oldX != x || oldY != y);
        Put(canvas, b, slide ? oldX : x, slide ? oldY : y, 5);
        if (motion && intro) {
            // found: floats up at the end of its line
            b.Opacity = 0; Move(b, UIElement.OpacityProperty, 0, full, 550, begin, 0); Move(tr, TranslateTransform.YProperty, 14, 0, 550, begin, 0);
            // a risky port: three slow blinks as it arrives, then it stays red. Nothing on the map moves for ever
            if (color == "red" && inLan) Move(dot, UIElement.OpacityProperty, 1, 0.3, 900, begin, 3);
        } else if (slide) {
            Move(b, Canvas.LeftProperty, oldX, x, 600, 0, 0); Move(b, Canvas.TopProperty, oldY, y, 600, 0, 0);
        }
        if (Enter != null) b.MouseEnter += Enter;
        if (Leave != null) b.MouseLeave += Leave;
        if (Click != null) b.MouseLeftButtonUp += Click;
        made.Box = b;
        return made;
    }

    static Ellipse Dot(double size, string color, HorizontalAlignment h, VerticalAlignment v, Thickness margin) {
        return new Ellipse { Width = size, Height = size, Fill = Brush(color), HorizontalAlignment = h, VerticalAlignment = v, Margin = margin };
    }

    // glyph, then "name  os · age" cut to the room left; the state dot sits at the right edge
    static Grid Row(object n, bool online) {
        var grid = new Grid();
        var row = new DockPanel { Margin = new Thickness(8, 0, 24, 0), VerticalAlignment = VerticalAlignment.Center, LastChildFill = true };
        var g = Text(Look(Glyphs, Str(n, "Kind")), 14, "#C4B5FD", false, true); g.Margin = new Thickness(0, 0, 8, 0); g.VerticalAlignment = VerticalAlignment.Center;
        DockPanel.SetDock(g, System.Windows.Controls.Dock.Left); row.Children.Add(g);
        var seen = Get(n, "TsSeen");
        string age = online ? "ออนไลน์" : seen != null ? Age(LanguagePrimitives.ConvertTo<DateTime>(seen)) : "ออฟไลน์";
        string label = Str(n, "Label"), os = Str(n, "Os");
        var t = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center, ToolTip = label + " · " + os + " · " + age };
        t.Inlines.Add(new Run(label) { FontSize = 12, Foreground = Brush("#F4F7FB") });
        t.Inlines.Add(new Run("  " + os + " · " + age) { FontSize = 11, Foreground = Brush(online ? "#86EFAC" : "#8F9BB3") });
        row.Children.Add(t); grid.Children.Add(row);
        return grid;
    }

    static Grid Face(object n, double w, bool tile) {
        var grid = new Grid();
        var st = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 6, 0) };
        string kind = Str(n, "Kind"), name = Str(n, "Name");
        var g = Text(Look(Glyphs, kind), tile ? 20 : 28, Yes(n, "IsRouter") ? "#F5C451" : kind == "unknown" ? "#6B7487" : "#DCE3F0", false, true);
        g.HorizontalAlignment = HorizontalAlignment.Center; g.Margin = new Thickness(0, 0, 0, tile ? 2 : 4); st.Children.Add(g);
        var t = Text(Str(n, "Label"), tile ? 11 : 13, "#F4F7FB", !tile, false); t.HorizontalAlignment = HorizontalAlignment.Center; t.MaxWidth = Math.Max(20, w - 10); st.Children.Add(t);
        if (!tile || name != "") {
            var ip = Text(name != "" ? Str(n, "Ip") : Look(Kinds, kind), tile ? 10 : 11, "#8F9BB3", false, false); ip.HorizontalAlignment = HorizontalAlignment.Center; st.Children.Add(ip);
        }
        grid.Children.Add(st);
        return grid;
    }

    // a port opened for a while: how long is left, under the device
    static void Badge(SshLanBox made, object n, double w, Grid grid) {
        object soon = null; var first = DateTime.MaxValue; var tips = new List<string>();
        foreach (var t in Items(n, "TempOpen")) {
            if (t == null || Get(t, "Expires") == null) continue;
            var e = LanguagePrimitives.ConvertTo<DateTime>(Get(t, "Expires"));
            tips.Add("พอร์ต " + Str(t, "Port") + " เหลือ " + Left(e));
            if (e < first) { first = e; soon = t; }
        }
        if (soon == null) return;
        var badge = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(6, 0, 28, 4), ToolTip = string.Join("\n", tips.ToArray()) };
        badge.Children.Add(Dot(6, "#F5C451", HorizontalAlignment.Left, VerticalAlignment.Center, new Thickness(0, 0, 4, 0)));
        var tb = Text("เปิด " + Str(soon, "Port") + " · " + Left(first), 9, "#F5C451", false, false); tb.VerticalAlignment = VerticalAlignment.Center; tb.MaxWidth = Math.Max(40, w - 40);
        badge.Children.Add(tb); grid.Children.Add(badge);
        made.TempText = tb; made.TempBadge = badge;
    }

    // --- a cable. ways: a list of points; ssh and Tailscale lines follow all of them, the others are the last drop to the device ---
    public static Shape Edge(Canvas canvas, object e, string color, string dash, double opacity, int begin, bool intro) {
        Shape l; string style = Str(e, "Style"); var ways = Points(Get(e, "Points"));
        if (style == "tailscale" || style == "ssh") {
            var p = new Polyline(); foreach (var pt in ways) p.Points.Add(pt); l = p;
            if (intro) Move(l, UIElement.OpacityProperty, 0, opacity, 500, begin, 0); else l.Opacity = opacity;
        } else {
            var s = new Line { X1 = Num(e, "X1"), Y1 = Num(e, "Y1"), X2 = Num(e, "X2"), Y2 = Num(e, "Y2"), Opacity = opacity }; l = s;
            // found: the cable draws out toward the device
            if (intro) { if (s.X1 != s.X2) Move(s, Line.X2Property, s.X1, s.X2, 500, begin, 0); Move(s, Line.Y2Property, s.Y1, s.Y2, 500, begin, 0); }
        }
        l.StrokeThickness = 2; l.Stroke = Brush(color);
        if (!string.IsNullOrEmpty(dash)) l.StrokeDashArray = Dash(dash);
        Put(canvas, l, 0, 0, 1);
        if (style == "ssh" && ways.Count > 0) {
            // an arrowhead pointing up into the box at each end the SSH goes to: one = one way, two = both ways
            string dir = Str(e, "Dir");
            if (dir == "out" || dir == "both") Arrow(canvas, ways[ways.Count - 1], color, opacity);
            if (dir == "in" || dir == "both") Arrow(canvas, ways[0], color, opacity);
        }
        return l;
    }
    static void Arrow(Canvas canvas, Point at, string color, double opacity) {
        var a = new Polygon { Fill = Brush(color), Opacity = opacity };
        a.Points.Add(at); a.Points.Add(new Point(at.X - 5, at.Y + 8)); a.Points.Add(new Point(at.X + 5, at.Y + 8));
        Put(canvas, a, 0, 0, 1);
    }
    public static List<Point> Points(object o) {
        var list = new List<Point>(); var all = (o is PSObject ? ((PSObject)o).BaseObject : o) as IEnumerable; if (all == null) return list;
        foreach (var raw in all) {
            var pair = (raw is PSObject ? ((PSObject)raw).BaseObject : raw) as IList;
            if (pair != null && pair.Count > 1) list.Add(new Point(LanguagePrimitives.ConvertTo<double>(pair[0]), LanguagePrimitives.ConvertTo<double>(pair[1])));
        }
        return list;
    }

    // the dots of one direction along one route, evenly spread over the trip from the first moment
    public static List<Hashtable> Dots(Canvas canvas, object route, bool forward, int count, int ms, string color) {
        var made = new List<Hashtable>(); var pts = Points(route); if (!forward) pts.Reverse();
        if (pts.Count < 2) return made;
        var at = new double[pts.Count];   // how far along the route each corner is
        for (int i = 1; i < pts.Count; i++) at[i] = at[i - 1] + (pts[i] - pts[i - 1]).Length;
        if (at[pts.Count - 1] < 1) return made;
        for (int k = 0; k < count; k++) {
            var tt = new TranslateTransform();
            var dot = new Ellipse { Width = 9, Height = 9, Fill = Brush(color), Stroke = Brush("#0B1220"), StrokeThickness = 1, IsHitTestVisible = false, RenderTransform = tt, CacheMode = new BitmapCache(2) };
            Put(canvas, dot, -4.5, -4.5, 4);
            // dot k starts k/n of the trip in, now: a positive delay would leave it resting at the canvas corner until its turn
            int begin = -(int)Math.Round((double)k * ms / count);
            Walk(new Walker { Look = dot, On = tt, Way = pts, At = at, Ms = ms, Since = watch.ElapsedMilliseconds + begin });
            var h = new Hashtable(StringComparer.OrdinalIgnoreCase); h["El"] = dot; h["Tt"] = tt; h["Fwd"] = forward; h["Begin"] = begin; made.Add(h);
        }
        return made;
    }
    // The dots are walked along by one timer, not by WPF animations: an animation with no end makes WPF draw without a pause, and then a click
    // waits up to 56 ms for its turn (95% of clicks, measured, with two dots). Walked by a timer at the same 60 steps a second it waits 0.1 ms
    sealed class Walker { public UIElement Look; public TranslateTransform On; public List<Point> Way; public double[] At; public int Ms; public long Since; }
    static readonly List<Walker> walkers = new List<Walker>();
    static readonly System.Diagnostics.Stopwatch watch = System.Diagnostics.Stopwatch.StartNew();
    static System.Windows.Threading.DispatcherTimer walk;
    static void Walk(Walker w) {
        walkers.Add(w); Step(w, watch.ElapsedMilliseconds); if (resting) w.Look.Visibility = Visibility.Hidden;
        if (walk == null) {
            walk = new System.Windows.Threading.DispatcherTimer(System.Windows.Threading.DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(16) };
            walk.Tick += delegate { long now = watch.ElapsedMilliseconds; foreach (var one in walkers) Step(one, now); };
        }
        Pace();
    }
    // while the progress bar slides, the bar is the one thing that moves: the dots leave the map and are back, where they would have been,
    // when it ends. Spread over the whole map they made up half of the work of every picture (1.8 s of processor time in 10 s against
    // 0.9 s), and up to 1 picture in 20 came late while the person was watching the bar
    static readonly List<TranslateTransform> sliding = new List<TranslateTransform>(); static bool resting;
    static void Pace() {
        if (resting != (sliding.Count > 0)) {
            resting = !resting; long now = watch.ElapsedMilliseconds;
            foreach (var one in walkers) { if (!resting) Step(one, now); one.Look.Visibility = resting ? Visibility.Hidden : Visibility.Visible; }
        }
        if (walk == null) return;
        if (walkers.Count > 0 && !resting) { if (!walk.IsEnabled) walk.Start(); } else walk.Stop();
    }
    // WPF waits for its next picture on a Windows timer, and when that timer comes a moment late the picture is skipped: 1 in 16 while the
    // bar slid, on a PC that does nothing else. So while a light slides, a thread watches the time since the last picture and asks for the
    // next one when it is due. It never makes more pictures than the screen shows, and it ends with the bar
    [System.Runtime.InteropServices.DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [System.Runtime.InteropServices.DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);
    sealed class Watcher { public volatile bool Over; }
    static Watcher watcher; static long seen; static int asked;
    // 15.6 ms, one picture of a 64 Hz screen: asking at 15 lost 1.5 pictures in 100, this 0.7 (measured on ten machines). A finer timer than Sleep is worse
    static readonly long due = System.Diagnostics.Stopwatch.Frequency * 156 / 10000;
    static void Seen(object s, EventArgs e) { System.Threading.Interlocked.Exchange(ref seen, watch.ElapsedTicks); }
    // not in the first seconds of the app: Windows is still setting up what it draws with, for 0.1 to 0.4 s, and asking for a picture then
    // makes the window wait for all of that. Not before the table is loaded either (ReadFonts): the first time this ran beside that, the window
    // waited until the table was done, 0.7 to 4 s on a slow disk
    const long SettledMs = 5000; static volatile bool settled;
    static void Nudge(TranslateTransform light) { light.Y = light.Y == 0 ? 0.01 : 0; }   // too small to see, enough to have a picture made
    static bool Late() { return settled && watch.ElapsedMilliseconds > SettledMs && watch.ElapsedTicks - System.Threading.Interlocked.Read(ref seen) >= due; }
    static void Ask() {
        System.Threading.Interlocked.Exchange(ref asked, 0);
        if (Late()) foreach (var light in sliding) Nudge(light);
    }
    static void KeepPace(System.Windows.Threading.Dispatcher ui) {
        LetGo(); var me = watcher = new Watcher(); Seen(null, null); CompositionTarget.Rendering += Seen; System.Threading.Interlocked.Exchange(ref asked, 0);
        var t = new System.Threading.Thread(delegate() {
            timeBeginPeriod(1);
            try {
                while (!me.Over && !ui.HasShutdownStarted) {
                    System.Threading.Thread.Sleep(1);
                    if (Late() && System.Threading.Interlocked.Exchange(ref asked, 1) == 0) ui.BeginInvoke(System.Windows.Threading.DispatcherPriority.Render, (Action)Ask);
                }
            } finally { timeEndPeriod(1); }
        });
        t.IsBackground = true; t.Priority = System.Threading.ThreadPriority.AboveNormal; t.Start();
    }
    static void LetGo() { if (watcher == null) return; watcher.Over = true; watcher = null; CompositionTarget.Rendering -= Seen; }
    static void Step(Walker w, long now) {
        double far = (double)((now - w.Since) % w.Ms) / w.Ms * w.At[w.At.Length - 1]; int i = 1;
        while (i < w.At.Length - 1 && w.At[i] < far) i++;
        double leg = w.At[i] - w.At[i - 1], part = leg > 0 ? (far - w.At[i - 1]) / leg : 0;
        w.On.X = w.Way[i - 1].X + (w.Way[i].X - w.Way[i - 1].X) * part; w.On.Y = w.Way[i - 1].Y + (w.Way[i].Y - w.Way[i - 1].Y) * part;
    }
    public static void StopDot(TranslateTransform tt) {
        walkers.RemoveAll(delegate(Walker w) { return w.On == tt; });
        Pace();
    }
    // how many dots are being moved right now, for the tests
    public static int Walking { get { return walkers.Count; } }
}
