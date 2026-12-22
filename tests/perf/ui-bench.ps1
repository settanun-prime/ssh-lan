# Drives the real window (scripts\app.ps1) the way a person would and measures how long the window's thread is stuck.
# A second thread knocks on the window's input queue every few milliseconds: the wait it sees is the wait a click would see.
param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$Out, [string]$Shots = '', [int]$Devices = 30, [switch]$Trace)
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-perf-' + [guid]::NewGuid().ToString('n'))
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type -ReferencedAssemblies WindowsBase, PresentationCore, ([powershell].Assembly.Location) -TypeDefinition @'
using System; using System.Collections.Generic; using System.Diagnostics; using System.Linq; using System.Threading; using System.Windows.Threading; using System.Windows.Media;
public static class Heart {
  static readonly Stopwatch W = Stopwatch.StartNew();
  static readonly List<double[]> Log = new List<double[]>();
  static readonly List<double> Frames = new List<double>();
  public static volatile bool Paused;
  [System.Runtime.InteropServices.DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
  [System.Runtime.InteropServices.DllImport("kernel32.dll")] static extern bool GetThreadTimes(IntPtr h, out long c, out long e, out long k, out long u);
  public static double Cpu { get { long c, e, k, u; GetThreadTimes(GetCurrentThread(), out c, out e, out k, out u); return (k + u) / 10000.0; } }
  public static double Now { get { return W.Elapsed.TotalMilliseconds; } }
  static double pending; static readonly List<string> Stacks = new List<string>();
  // which script lines the window's thread is in whenever it has not answered for 90 ms (names what to fix, changes no number)
  public static void Watch(Dispatcher d, System.Management.Automation.Runspaces.Runspace rs) {
    var t = new Thread(() => { while (!d.HasShutdownStarted) { Thread.Sleep(20); double p = pending; if (p == 0 || Now - p < 90) continue;
      double at = Now; string txt; try { txt = string.Join(" < ", rs.Debugger.GetCallStack().Take(7).Select(f => f.FunctionName + ":" + f.ScriptLineNumber).ToArray()); } catch (Exception e) { txt = e.GetType().Name; }
      lock (Stacks) Stacks.Add(string.Format("{0:0} (waiting {1:0}) {2}", at, at - p, txt)); } });
    t.IsBackground = true; t.Priority = ThreadPriority.Highest; t.Start();
  }
  public static string[] TakeStacks() { lock (Stacks) { var a = Stacks.ToArray(); Stacks.Clear(); return a; } }
  public static void Start(Dispatcher d) {
    var t = new Thread(() => { var ev = new AutoResetEvent(false);
      while (!d.HasShutdownStarted) { if (Paused) { Thread.Sleep(20); continue; } double s = Now; pending = s;
        d.BeginInvoke(DispatcherPriority.Input, (Action)(() => { pending = 0; lock (Log) Log.Add(new double[] { s, Now - s }); ev.Set(); }));
        if (!ev.WaitOne(120000)) return; Thread.Sleep(4); } });
    t.IsBackground = true; t.Priority = ThreadPriority.AboveNormal; t.Start();
  }
  // max and 95th percentile wait between two moments
  public static double[] Stats(double from, double to) {
    lock (Log) { var a = Log.Where(x => x[0] + x[1] >= from && x[0] <= to).Select(x => x[1]).OrderBy(x => x).ToArray();
      return a.Length == 0 ? new double[] { to - from, to - from, 0, from } : new double[] { a[a.Length - 1], a[(int)((a.Length - 1) * 0.95)], a.Length, Log.Where(x => x[0] + x[1] >= from && x[0] <= to).OrderByDescending(x => x[1]).First()[0] }; }
  }
  // the moment the first frame after now has been drawn
  public static double[] FirstFrame(Dispatcher d) { var r = new double[] { Now, -1 }; d.BeginInvoke(DispatcherPriority.Loaded, (Action)(() => { r[1] = Now - r[0]; })); return r; }
  static double last; static TimeSpan lastPic; static readonly List<double> Pics = new List<double>();
  public static void Frame(object s, EventArgs e) { var pic = ((RenderingEventArgs)e).RenderingTime; if (pic == lastPic) return; if (lastPic != TimeSpan.Zero) Pics.Add((pic - lastPic).TotalMilliseconds); lastPic = pic; var n = Now; if (last > 0) Frames.Add(n - last); last = n; }
  public static void FramesOn() { Frames.Clear(); Pics.Clear(); lastPic = TimeSpan.Zero; last = 0; CompositionTarget.Rendering += Frame; }
  [System.Runtime.InteropServices.DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint ms);
  public static double[] Pictures() { var a = Pics.OrderBy(x => x).ToArray(); return a.Length == 0 ? new double[] { 0, 0 } : new double[] { a[a.Length / 2], a[(int)((a.Length - 1) * 0.95)] }; }
  public static string Late() { return string.Format("{0} came more than 18 ms after the one before, {1} pictures skipped; longest {2}", Frames.Count(x => x > 18), Pics.Count(x => x > 20), string.Join(" ", Frames.OrderByDescending(x => x).Take(12).Select(x => ((int)x).ToString()).ToArray())); }
  public static double[] FramesOff() { CompositionTarget.Rendering -= Frame; var a = Frames.OrderBy(x => x).ToArray(); return a.Length == 0 ? new double[] { 0, 0, 0 } : new double[] { a[a.Length / 2], a[(int)((a.Length - 1) * 0.95)], a.Length }; }
}
'@
# a server has window animations switched off and a PC has them on: measure what a PC does
Add-Type -Namespace Perf -Name Spi -MemberDefinition '[DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfo(uint a, uint p, IntPtr v, uint f);'
[void][Perf.Spi]::SystemParametersInfo(0x1043, 0, [IntPtr]1, 0)
$R = [ordered]@{ animations_on = [Windows.SystemParameters]::ClientAreaAnimation; render_tier = [Windows.Media.RenderCapability]::Tier -shr 16 }
$script:Shot = {
    param($Win, $Name)
    if (-not $Shots -or -not $Win) { return }
    try {
        $v = $Win.Content
        $b = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$v.ActualWidth), ([int]$v.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
        $dv = New-Object Windows.Media.DrawingVisual; $dc = $dv.RenderOpen()
        $dc.DrawRectangle((New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(14, 18, 27))), $null, (New-Object Windows.Rect 0, 0, $v.ActualWidth, $v.ActualHeight))
        $dc.DrawRectangle((New-Object Windows.Media.VisualBrush $v), $null, (New-Object Windows.Rect 0, 0, $v.ActualWidth, $v.ActualHeight)); $dc.Close()
        $b.Render($dv)
        $e = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $e.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($b))
        $f = [IO.File]::Create((Join-Path $Shots "$Name.png")); try { $e.Save($f) } finally { $f.Close() }
    } catch { Write-Host "shot ${Name}: $($_.Exception.Message)" }
}
$script:Press = { param($Btn) $Btn.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
$dead = '10.255.255.1'   # an address nothing answers on
$script:FakeRows = @(foreach ($i in 1..$Devices) {
    [pscustomobject]@{
        Online = ($i % 7 -ne 0); Dot = '#4ADE80'; Name = $(if ($i -eq 1) { 'router' } else { "BOX-{0:00}" -f $i }); NameFrom = 'DNS'; Ip = "192.0.2.$i"; Mac = ('02-00-00-00-00-{0:X2}' -f $i); Os = $(if ($i % 3) { 'Windows' } else { 'Ubuntu' }); Ttl = 64
        Ports = [int[]]@(22, 80, 445); Services = 'SSH, HTTP, SMB'; Alias = $(if ($i -in 3, 4, 5) { "box-$i" } else { '' }); User = 'user'; Note = $(if ($i -eq 1) { 'เราเตอร์' } elseif ($i -eq 2) { 'เครื่องนี้' } else { '' })
        Evidence = 'ตอบ: ping + ARP + port 22,80,445 | ชื่อ: DNS'; Clash = ''; HostKey = ''; MovedFrom = ''
    }
})
$script:DeadRow = [pscustomobject]@{ Online = $true; Dot = '#4ADE80'; Name = ''; NameFrom = ''; Ip = $dead; Mac = ''; Os = ''; Ttl = 0; Ports = [int[]]@(); Services = ''; Alias = ''; User = ''; Note = ''; Evidence = 'test'; Clash = ''; HostKey = ''; MovedFrom = '' }
$script:Idle = { -not $script:Busy -and -not $script:MapPs -and -not $script:ScanPs -and -not $script:MapDrawQ }

# Name, what starts it, when it is over. Each one is timed from the start until it is over and the window has been calm for 250 ms
$steps = New-Object System.Collections.Generic.Queue[object]
$add = { param($Name, $Do, $Until, $Max = 60000) $steps.Enqueue(@{ Name = $Name; Do = $Do; Until = $Until; Max = $Max }) }
& $add 'startup' { } { (([Diagnostics.Stopwatch]::GetTimestamp() - $script:LoadedAt) / [Diagnostics.Stopwatch]::Frequency) -gt 6 -and ($script:MapPs -or $script:MapData) }
& $add 'shot_1' { & $script:Shot $window 'main-scanning' } { $true }
& $add 'first_scan' { } { -not $script:MapPs -and -not $script:MapDrawQ } 90000
& $add 'test_button' { $script:FF = [Heart]::FirstFrame($window.Dispatcher); & $script:Press (Find 'BtnTest') } { & $script:Idle }
& $add 'shot_2' { & $script:Shot $window 'main-log' } { $true }
& $add 'find_ssh_hosts' { (Find 'PairBox').Text = ''; & $script:Press (Find 'BtnPair') } { & $script:Idle }
& $add 'map_draw' {
    Show-MainTab 'map'
    $script:MapAuto.Stop()
    $script:MapDevices = $script:FakeRows
    $script:MapData = @{ Audit = $null; Peers = @(); Local = $null; Ssh = $null }
    $script:MapView = 'link'; Update-MapModel
} { -not $script:MapDrawQ -and -not $script:MapPs }
& $add 'map_settle' { } { [Heart]::Now - $script:T0 -gt 3500 }
& $add 'shot_3' { & $script:Shot $window 'main-map' } { $true }
& $add 'map_view_group' { & $script:Press (Find-Map 'BtnMapGroup') } { -not $script:MapDrawQ }
& $add 'map_view_link' { & $script:Press (Find-Map 'BtnMapLink') } { -not $script:MapDrawQ }
& $add 'map_select' { Select-MapNode '02-00-00-00-00-03' } { -not $script:MapDrawQ -and -not ($script:MapSideQ -and $script:MapSideQ.Count) -and ([Heart]::Now - $script:T0) -gt 600 }
& $add 'shot_4' { & $script:Shot $window 'main-side' } { $true }
& $add 'map_resize' {
    $script:RN = 0
    $script:RT = New-Object Windows.Threading.DispatcherTimer; $script:RT.Interval = [TimeSpan]::FromMilliseconds(16)
    $script:RT.Add_Tick({ $script:RN++; $window.Width = 1280 - 8 * [Math]::Min($script:RN, 40 - $script:RN); if ($script:RN -ge 40) { $script:RT.Stop() } }); $script:RT.Start()
} { $script:RN -ge 40 -and -not $script:MapDrawQ -and ([Heart]::Now - $script:T0) -gt 1500 }
& $add 'idle' { $script:Cpu0 = (Get-Process -Id $PID).TotalProcessorTime.TotalMilliseconds; $script:C0 = [Heart]::Now } { ([Heart]::Now - $script:T0) -gt 5000 }
& $add 'frames' {
    $R['idle_cpu_pct_of_core'] = [Math]::Round(100 * ((Get-Process -Id $PID).TotalProcessorTime.TotalMilliseconds - $script:Cpu0) / ([Heart]::Now - $script:C0), 1)
    # how smooth is it while something moves: the app's own progress bar, over the map with its pulses
    Start-SshLanBusyMotion; [Heart]::FramesOn() } { ([Heart]::Now - $script:T0) -gt 10000 }
if ($Trace) {
    $keep = @($steps.ToArray() | Where-Object { $_.Name -in 'startup', 'first_scan' }); $steps.Clear(); foreach ($k in $keep) { $steps.Enqueue($k) }
    $say = { param($What) $fr = [Heart]::FramesOff(); $pc = [Heart]::Pictures(); Write-Host ("  frames {0}: arrived p50 {1:0.0} p95 {2:0.0}, pictures p50 {3:0.0} p95 {4:0.0}, {5}" -f $What, $fr[0], $fr[1], $pc[0], $pc[1], $fr[2]); Write-Host "    $([Heart]::Late())" }
    $five = { ([Heart]::Now - $script:T0) -gt 4000 }
    & $add 'x_map' { Show-MainTab 'map'; $script:MapAuto.Stop(); $script:MapDevices = $script:FakeRows; $script:MapData = @{ Audit = $null; Peers = @(); Local = $null; Ssh = $null }; $script:MapView = 'link'; Update-MapModel } { ([Heart]::Now - $script:T0) -gt 4000 }
    $script:Dot = { $d = New-Object Windows.Shapes.Ellipse; $d.Width = 9; $d.Height = 9; $d.Fill = [Windows.Media.Brushes]::Green; $d.RenderTransform = New-Object Windows.Media.TranslateTransform; $d.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $ea); $d }
    & $add 'x_0' { [Heart]::Paused = $true; $script:Drive.Interval = [TimeSpan]::FromMilliseconds(1000); $script:MapFlowTimer.Stop(); Start-SshLanBusyMotion
        $script:XW = New-Object Windows.Window; $script:XC = New-Object Windows.Window; $script:XK = New-Object Windows.Window
        foreach ($w in $XW, $XC, $XK) { $w.Width = 1000; $w.Height = 720; $w.ShowInTaskbar = $false; $w.Content = & $script:Dot }
        [Windows.Shell.WindowChrome]::SetWindowChrome($XC, [Windows.Shell.WindowChrome]::GetWindowChrome($window).Clone()); $XC.WindowStyle = $window.WindowStyle
        $XK.Background = [Windows.Media.Brushes]::Black
        foreach ($w in $XW, $XC, $XK) { $w.Show(); $w.Hide() } } { $true }
    $script:Bg = $null
    foreach ($round in 1..2) {
        & $add "x_a$round" { $window.WindowState = 'Normal'; $window.Show(); [Heart]::FramesOn() } $five
        & $add "x_b$round" { & $say 'A app'; if ($script:MapPulse) { $MapPulse.BeginAnimation([Windows.Media.Brush]::OpacityProperty, $null) } else { Write-Host '  no pulse brush' }; [Heart]::FramesOn() } $five
        & $add "x_c$round" { & $say 'B no pulse'; Show-MainTab 'log'; [Heart]::FramesOn() } $five
        & $add "x_d$round" { & $say 'C no map'; $script:Bg = $window.Content.Children | Where-Object { $_.Name -eq 'MainCard' } | ForEach-Object { $_.Child.Children[0] }; $Bg.Visibility = 'Collapsed'; [Heart]::FramesOn() } $five
        & $add "x_e$round" { & $say 'D no background'; $script:Bar = Find 'BusyBar'; $script:BarW = $Bar.Width; $script:Kids = @($Bar.Child.Background); $Bar.Child.Background = [Windows.Media.Brushes]::Gray; [Heart]::FramesOn() } $five
        & $add "x_f$round" { & $say 'E plain bar'; $Bar.Child.Background = $Kids[0]; $Bg.Visibility = 'Visible'; $Bg.CacheMode = $null; [Heart]::FramesOn() } $five
        & $add "x_g$round" { & $say 'F background not kept'; $Bg.CacheMode = New-Object Windows.Media.BitmapCache; $window.WindowState = 'Minimized'; $XW.Show(); [Heart]::FramesOn() } $five
        & $add "x_h$round" { & $say 'G dot'; $XW.Hide(); $window.WindowState = 'Normal'; Show-MainTab 'map'; if ($script:MapPulse) { Start-MapAnim $script:MapPulse ([Windows.Media.Brush]::OpacityProperty) 1 0.25 1200 0 -Forever -Reverse -Linear } } { $true }
    }
    & $add 'x_last' { [Heart]::Paused = $false; $script:Drive.Interval = [TimeSpan]::FromMilliseconds(20) } { $true }
    & $add 'x_end' { $script:Finish.Invoke() } { $true }
}
& $add 'open_scan_window' {
    $fr = [Heart]::FramesOff(); $R['frame_p95_ms'] = [Math]::Round($fr[1], 1); $R['frame_p50_ms'] = [Math]::Round($fr[0], 1); $pc = [Heart]::Pictures(); $R['picture_p50_ms'] = [Math]::Round($pc[0], 1); $R['picture_p95_ms'] = [Math]::Round($pc[1], 1); $R['frame_count'] = $fr[2]
    Stop-SshLanBusyMotion; & $script:Press (Find 'BtnLanScan')
} { $script:ScanWin -and $script:ScanWin.IsLoaded -and $script:ScanWin.Content.ActualWidth -gt 0 }
& $add 'scan_window_idle' { } { & $script:Idle } 90000
& $add 'scan_window_rows' { (Find-Scan 'HostGrid').ItemsSource = $script:FakeRows } { ([Heart]::Now - $script:T0) -gt 500 }
& $add 'shot_5' { & $script:Shot $script:ScanWin 'scan' } { $true }
& $add 'open_ssh_dead' { (Find-Scan 'HostGrid').ItemsSource = @($script:DeadRow); (Find-Scan 'HostGrid').SelectedIndex = 0; & $script:Press (Find-Scan 'BtnSsh') } { & $script:Idle }
& $add 'diagnose_dead' { & $script:Press (Find-Scan 'BtnDiagnose') } { & $script:Idle }
& $add 'run_command_dead' { (Find-Scan 'CmdBox').Text = 'hostname'; & $script:Press (Find-Scan 'BtnRun') } { & $script:Idle }
& $add 'invite_start' { & $script:Press (Find-Scan 'BtnInvite') } { $script:Invite -and (& $script:Idle) } 30000
& $add 'shot_6' { & $script:Shot $script:ScanWin 'scan-invite' } { $true }
& $add 'invite_stop' { & $script:Press (Find-Scan 'BtnStopInvite') } { -not $script:Invite -and -not $script:InviteClosing -and (& $script:Idle) }
# does the title button fill the screen and give the old size back? (the version before had no such button)
& $add 'maximize' { if (Find 'Maximize') { $script:W0 = $window.ActualWidth; & $script:Press (Find 'Maximize') } } { ([Heart]::Now - $script:T0) -gt 900 }
& $add 'restore' {
    if (Find 'Maximize') {
        $R['maximized_width'] = [int]$window.ActualWidth; $R['screen_width'] = [int][Windows.SystemParameters]::WorkArea.Width
        & $script:Shot $window 'main-maximized'; & $script:Press (Find 'Maximize')
    }
} { ([Heart]::Now - $script:T0) -gt 900 }
# text that does not fit where it stands: every visible label of the main and the scan window
& $add 'layout' {
    if (Find 'Maximize') { $R['restored_ok'] = [Math]::Abs($window.ActualWidth - $script:W0) -lt 2 }
    $cut = New-Object System.Collections.Generic.List[string]
    $walk = {
        param($el, $where)
        if ($el -is [Windows.UIElement] -and -not $el.IsVisible) { return }
        if ($el -is [Windows.Controls.TextBlock] -and $el.Text -and $el.ActualWidth -gt 0) {
            $ft = New-Object Windows.Media.FormattedText $el.Text, ([Globalization.CultureInfo]::CurrentCulture), 'LeftToRight', (New-Object Windows.Media.Typeface $el.FontFamily, $el.FontStyle, $el.FontWeight, $el.FontStretch), $el.FontSize, ([Windows.Media.Brushes]::White), 1.0
            if ("$($el.TextWrapping)" -eq 'NoWrap' -and $ft.WidthIncludingTrailingWhitespace -gt $el.ActualWidth + 2) { $cut.Add("${where}: '$($el.Text)' needs $([int]$ft.Width) has $([int]$el.ActualWidth)") }
        }
        for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($el); $i++) { & $walk ([Windows.Media.VisualTreeHelper]::GetChild($el, $i)) $where }
    }
    & $walk $window 'main'; & $walk $script:ScanWin 'scan'
    $cut | ForEach-Object { Write-Host "cut off: $_" }
    $R['labels_cut_off'] = $cut.Count
} { $true }
# not a speed: does what is typed in the range box reach the scan?
& $add 'range_box' { (Find-Scan 'RangeBox').Text = '127.0.0.1'; & $script:Press (Find-Scan 'BtnScan') } { & $script:Idle } 90000
& $add 'range_box_check' { $got = @((Find-Scan 'HostGrid').ItemsSource); $R['range_box_works'] = $got.Count -gt 0 -and @($got | Where-Object { $_.Ip -ne '127.0.0.1' }).Count -eq 0; $R['range_box_rows'] = $got.Count } { $true }

$script:Cur = $null; $script:T0 = 0; $script:DoneAt = 0; $script:FF = $null
$script:Finish = {
    $script:Drive.Stop()
    if ($script:FF) { $R['click_first_frame_ms'] = [Math]::Round($script:FF[1], 1) }
    [pscustomobject]$R | ConvertTo-Json | Set-Content -LiteralPath $Out -Encoding UTF8
    [Environment]::Exit(0)
}
$script:Drive = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
$script:Drive.Interval = [TimeSpan]::FromMilliseconds(20)
$script:Drive.Add_Tick({
    try {
        if (-not $window -or -not $window.IsLoaded) { return }
        if (-not $script:LoadedAt) { $script:LoadedAt = [Diagnostics.Stopwatch]::GetTimestamp(); $script:LoadedH = [Heart]::Now; [Heart]::Start($window.Dispatcher); [Heart]::Watch($window.Dispatcher, [runspace]::DefaultRunspace)
        }
        # when the last control of the left panel can be read
        if (-not $R.Contains('controls_ready_ms') -and $script:LoadedAt) {
            $vis = @((Find 'LeftPanel').Children | Where-Object { $_.Visibility -eq 'Visible' })
            if ($vis -and $vis[-1].Opacity -ge 0.95 -and (Find 'MainCard').Opacity -ge 0.95 -and ([Heart]::Now - $script:LoadedH) -gt 60) { $R['controls_ready_ms'] = [int]([Heart]::Now - $script:LoadedH) }
        }
        if (-not $R.Contains('map_first_devices_ms') -and $script:MapEls -and $script:MapEls.Count) { $R['map_first_devices_ms'] = [int]([Heart]::Now - $script:LoadedH) }
        if (-not $R.Contains('map_scan_done_ms') -and $script:MapData) { $R['map_scan_done_ms'] = [int]([Heart]::Now - $script:LoadedH) }
        if (-not $script:Cur) {
            if (-not $steps.Count) { & $script:Finish; return }
            $script:Cur = $steps.Dequeue(); $script:DoneAt = 0; $script:T0 = [Heart]::Now
            Write-Host "step $($script:Cur.Name)"
            & $script:Cur.Do
            return
        }
        $now = [Heart]::Now
        $late = $now - $script:T0 -gt $script:Cur.Max
        if (-not $script:DoneAt) { if ($late -or (& $script:Cur.Until)) { $script:DoneAt = $now }; return }
        if ($now - $script:DoneAt -lt 250) { return }
        if ($script:Cur.Name -like 'shot_*') { $script:Cur = $null; return }
        $s = [Heart]::Stats($script:T0, $now)
        if ($s[0] -gt 100) { Write-Host "  $($script:Cur.Name): held for $([int]$s[0]) ms, $([int]($s[3] - $script:LoadedH)) ms after the window loaded" }
        $st = [Heart]::TakeStacks()
        if ($s[0] -gt 100) { foreach ($l in $st) { if ($l -match '^(\d+) (.*)$') { Write-Host "    at $([int]$Matches[1] - [int]$script:LoadedH) $($Matches[2])" } } }
        $R["$($script:Cur.Name)_block_ms"] = [int]$s[0]
        $R["$($script:Cur.Name)_p95_ms"] = [Math]::Round($s[1], 1)
        $R["$($script:Cur.Name)_total_ms"] = [int]($script:DoneAt - $script:T0)
        if ($late) { $R["$($script:Cur.Name)_timeout"] = $true }
        $script:Cur = $null
    } catch { Write-Host "[!] $($script:Cur.Name): $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; $R["$($script:Cur.Name)_error"] = $_.Exception.Message; $script:Cur = $null }
})
# Windows wakes a sleeping thread every 15.6 ms unless a program asks for finer steps, and with no screen to follow that is all a
# frame can wait for: ask for 1 ms, for the empty window and for both versions of the app alike
[void][Heart]::timeBeginPeriod(1)
# the best this machine can do: the same frame count on a small window with one moving dot in it, before the app starts
$ew = New-Object Windows.Window; $ew.Width = 300; $ew.Height = 200; $ew.ShowInTaskbar = $false
$ed = New-Object Windows.Shapes.Ellipse; $ed.Width = 9; $ed.Height = 9; $ed.Fill = [Windows.Media.Brushes]::Green; $ed.RenderTransform = New-Object Windows.Media.TranslateTransform; $ew.Content = $ed; $ew.Show()
$ea = New-Object Windows.Media.Animation.DoubleAnimation 0, 90, ([TimeSpan]::FromSeconds(2)); $ea.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
$ed.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $ea)
$pump = New-Object Windows.Threading.DispatcherFrame
$et = New-Object Windows.Threading.DispatcherTimer; $et.Interval = [TimeSpan]::FromSeconds(3)
$et.Add_Tick({ $et.Stop(); $fr = [Heart]::FramesOff(); $R['frame_empty_p50_ms'] = [Math]::Round($fr[0], 1); $R['frame_empty_p95_ms'] = [Math]::Round($fr[1], 1); $pc = [Heart]::Pictures(); $R['picture_empty_p50_ms'] = [Math]::Round($pc[0], 1); $R['picture_empty_p95_ms'] = [Math]::Round($pc[1], 1); $pump.Continue = $false })
$et.Start(); [Heart]::FramesOn(); [Windows.Threading.Dispatcher]::PushFrame($pump); $ew.Close()
$script:Drive.Start()
. (Join-Path $AppRoot 'scripts\app.ps1')
