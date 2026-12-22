param([switch]$Startup)
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Windows.Forms
. (Join-Path $PSScriptRoot 'ssh-lan-common.ps1')
. (Get-SshLanMainScript)

$root = Get-SshLanPackageRoot
$settings = Get-SshLanSettings
$script:Busy = $false

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class SshLanWindowIdentity {
 [DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
 [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
 public const int WM_SETICON = 0x0080;
}
'@
# same id as the Start Menu shortcut below — without a matching shortcut Win11 shows a blank taskbar icon
$script:SshLanAppUserModelId = 'SshLan.PrimeStudio'
$null = [SshLanWindowIdentity]::SetCurrentProcessExplicitAppUserModelID($script:SshLanAppUserModelId)

$markup = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan-ui.xaml'), [Text.Encoding]::UTF8)
$reader = [Xml.XmlReader]::Create([IO.StringReader]::new($markup))
try { $window = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Dispose() }
function Find([string]$Name) { $window.FindName($Name) }
. (Join-Path $PSScriptRoot 'job-ui.ps1')

$logoPath = Join-Path $root 'assets\ssh-lan-logo.png'
$icoPath = Join-Path $root 'assets\ssh-lan.ico'
if (Test-Path -LiteralPath $logoPath) {
    try {
        $logo = New-Object Windows.Media.Imaging.BitmapImage
        $logo.BeginInit()
        $logo.UriSource = New-Object Uri($logoPath, [UriKind]::Absolute)
        $logo.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $logo.EndInit()
        (Find 'Logo').Source = $logo
    } catch {}
}
# .ico for the window/taskbar (PNG as Window.Icon often leaves the Win11 pill blank)
if (Test-Path -LiteralPath $icoPath) {
    try {
        $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create(
            (New-Object Uri($icoPath, [UriKind]::Absolute)),
            [Windows.Media.Imaging.BitmapCreateOptions]::None,
            [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        )
    } catch {
        if ((Find 'Logo').Source) { $window.Icon = (Find 'Logo').Source }
    }
} elseif ((Find 'Logo').Source) {
    $window.Icon = (Find 'Logo').Source
}

# clicks and drawing go ahead of everything the app does in the background
try { [Threading.Thread]::CurrentThread.Priority = 'AboveNormal' } catch { }
$script:Brushes = @{}
function New-Brush([string]$Hex) {
    $b = $script:Brushes[$Hex]
    if (-not $b) { $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Hex); $b.Freeze(); $script:Brushes[$Hex] = $b }
    return $b
}

# the right panel: 'map' (the network map, shown first) or 'log' (what each button did)
function Show-MainTab([string]$Tab) {
    $map = $Tab -eq 'map'
    (Find 'MapHost').Visibility = $(if ($map) { 'Visible' } else { 'Collapsed' })
    (Find 'LogScroll').Visibility = $(if ($map) { 'Collapsed' } else { 'Visible' })
    (Find 'TabMap').BorderBrush = New-Brush $(if ($map) { '#F5C451' } else { '#00000000' })
    (Find 'TabLog').BorderBrush = New-Brush $(if ($map) { '#00000000' } else { '#F5C451' })
    (Find 'TabMapText').Foreground = New-Brush $(if ($map) { '#F5C451' } else { '#8F9BB3' })
    (Find 'TabLogText').Foreground = New-Brush $(if ($map) { '#8F9BB3' } else { '#F5C451' })
    (Find 'TabMapText').FontWeight = $(if ($map) { 'SemiBold' } else { 'Normal' })
    (Find 'TabLogText').FontWeight = $(if ($map) { 'Normal' } else { 'SemiBold' })
    if (-not $map) { (Find 'TabLogDot').Visibility = 'Collapsed' }
}

function Add-Log([string]$Line) {
    # a new line while the map is showing: a dot on the log tab says there is something to read
    if ((Find 'LogScroll').Visibility -ne 'Visible' -and $script:ChromeStarted) { (Find 'TabLogDot').Visibility = 'Visible' }
    $color = '#F4F7FB'
    if ($Line -match '\[✓\]') { $color = '#4ADE80' } elseif ($Line -match '\[!\]') { $color = '#F5C451' }
    $row = [Windows.Controls.TextBlock]::new()
    $stamp = [Windows.Documents.Run]::new('[' + [datetime]::Now.ToString('HH:mm:ss') + '] ')
    $stamp.Foreground = New-Brush '#6B7487'
    $body = [Windows.Documents.Run]::new($Line)
    $body.Foreground = New-Brush $color
    [void]$row.Inlines.Add($stamp)
    [void]$row.Inlines.Add($body)
    if (-not $script:LogFont) { $script:LogFont = [Windows.Media.FontFamily]::new('Leelawadee UI') }
    $row.FontFamily = $script:LogFont
    $row.FontSize = 13
    $row.TextWrapping = 'Wrap'
    $row.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    $list = Find 'LogList'
    # the newest 400 lines: an app left open for days must not get slower with every line
    while ($list.Children.Count -ge 400) { $list.Children.RemoveAt(0) }
    [void]$list.Children.Add($row)
    (Find 'LogScroll').ScrollToEnd()
    if ($script:ScanWin) {
        $say = $script:ScanWin.FindName('ScanLog')
        $say.Text = $Line.Trim(); $say.ToolTip = $Line.Trim(); $say.Foreground = New-Brush $color
    }
}

# why a click did nothing, shown over what the person is looking at for a few seconds; the log keeps it
function Show-Problem([string]$Text) {
    Add-Log "[!] $Text"
    (Find 'ToastText').Text = $Text
    $toast = Find 'Toast'
    $toast.Visibility = 'Visible'
    Start-Fade $toast 0 120
    if (-not $script:ToastTimer) {
        $script:ToastTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
        $script:ToastTimer.Interval = [TimeSpan]::FromSeconds(6)
        $script:ToastTimer.Add_Tick({ $script:ToastTimer.Stop(); (Find 'Toast').Visibility = 'Collapsed' })
    }
    $script:ToastTimer.Stop(); $script:ToastTimer.Start()
}

# a button that needs administrator rights: offer the way there instead of only saying no
function Test-AdminOrOffer([string]$What) {
    if (Test-SshLanUiAdmin) { return $true }
    $ask = Show-AppMessage ("$What ต้องใช้สิทธิ์ผู้ดูแลของ Windows`n`nเปิดโปรแกรมใหม่แบบผู้ดูแลเลยไหม (Windows จะถามยืนยันหนึ่งครั้ง)") 'YesNo' 'Question'
    if ($ask -eq 'Yes') { Start-ElevatedApp }
    return $false
}

function Start-Fade([System.Windows.UIElement]$Element, [double]$From, [int]$Ms) {
    if (-not $Element) { return }
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation($From, 1, ([TimeSpan]::FromMilliseconds($Ms)))
    $Element.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $anim)
}

(Find 'VersionText').Text = 'v' + (Get-SshLanVersion)

function Test-SshLanUiAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
}

function Set-ServiceDot($Svc) {
    $hex = if (-not $Svc) { '#6B7487' } elseif ("$($Svc.Status)" -eq 'Running') { '#4ADE80' } else { '#F87171' }
    $brush = New-Brush $hex
    (Find 'SvcDot').Fill = $brush
    (Find 'SvcRing').Fill = $brush
    (Find 'SvcRing').Visibility = if ($Svc) { 'Visible' } else { 'Hidden' }
}

# what the header and the left panel show is read by a worker; until then the last known state stays on screen
$script:Chrome = $null
$script:ChromeThen = New-Object 'System.Collections.Generic.List[scriptblock]'

# is this PC an SSH server? Asked on every click, so from the registry (no service query on the window's thread)
function Test-UiServer {
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services\sshd')
    if (-not $k) { return $false }
    $k.Dispose(); return $true
}

function Set-ChromeRole {
    $admin = Test-SshLanUiAdmin
    (Find 'AdminBadge').Text = if ($admin) { 'Admin' } else { '' }
    (Find 'BtnAdmin').Visibility = if ($admin) { 'Collapsed' } else { 'Visible' }
    $server = Test-UiServer
    (Find 'RoleLine').Text = (Find $(if ($server) { 'StrRoleServer' } else { 'StrRoleClient' })).Text
    (Find 'BtnPrimary').Content = (Find $(if ($server) { 'StrHarden' } else { 'StrClient' })).Text
    foreach ($name in @('BtnRemove', 'IpPanel', 'SubnetBox', 'SubnetLabel', 'BtnAddClient')) { (Find $name).Visibility = $(if ($server) { 'Visible' } else { 'Collapsed' }) }
}

function Update-Chrome([scriptblock]$Then = $null) {
    Set-ChromeRole
    if ($Then) { $script:ChromeThen.Add($Then) }
    # one at a time: a second ask while one runs is done once, after it
    if ($script:ChromeJob) { $script:ChromeAgain = $true; return }
    $script:ChromeJob = Start-UiWork {
        $lan = Get-SshLanPrimaryLanIp
        $svc = Get-Service sshd -ErrorAction SilentlyContinue
        @{
            Lan = $(if ($lan) { $lan } else { '-' }); Was = $(if ($lan) { Get-SshLanIpChange $lan }); Mode = $(if ($lan) { Get-SshLanIpMode $lan })
            Extras = @(Get-SshLanExtraIps); Svc = $(if ($svc) { "$($svc.Status)" } else { '' }); Cidr = (Get-SshLanLocalCidr)
        }
    } -Then {
        param($j)
        $script:ChromeJob = $null
        $c = $j.Result[-1]
        if ($c) { $script:Chrome = $c; Add-UiLater { param($c) Show-Chrome $c } $c } elseif ($j.Error) { Add-Log "[!] $($j.Error)" }
        if ($script:ChromeAgain) { $script:ChromeAgain = $false; Update-Chrome; return }
        $then = $script:ChromeThen.ToArray(); $script:ChromeThen.Clear()
        foreach ($t in $then) { Add-UiLater $t }
    }
}

function Show-Chrome($C) {
    $lan = $C.Lan
    if ($C.Was) {
        $was = $C.Was
        $last = ($was -split '\.')[-1]
        Add-Log "[!] เลข IP ของเครื่องนี้เปลี่ยนจาก $was เป็น $lan เครื่องอื่นที่จำ $was ไว้ (ssh config, ไฟร์วอลล์) จะต่อเข้ามาไม่ได้"
        Add-Log "    แก้ง่ายสุด: ใส่ $last ในช่อง 'เลข IP คงที่ใหม่' แล้วกด 'ตั้งเลข IP คงที่' เพื่อใช้เลขเดิมต่อ (เครื่องนั้นไม่ต้องแก้อะไร) หรือแลกกุญแจใหม่ผ่าน 'เพิ่มกุญแจเครื่องอื่น' เพื่อให้เขาได้เลขใหม่"
    }
    $extras = @($C.Extras)
    if ((Find 'IpLine').Text -ne $lan) { (Find 'IpLine').Text = $lan; Start-Fade (Find 'IpLine') 0.35 200 }
    # says whether the fixed IP really stuck: Manual on the adapter = fixed, otherwise the router handed it out.
    # the address alone on the big line; how it is set and any temporary address on a quiet line under it
    (Find 'IpModeLine').Text = $(switch ($C.Mode) { 'static' { 'คงที่' } 'dhcp' { 'อัตโนมัติ (DHCP)' } default { '' } }) +
        $(if ($extras) { " · รับการเชื่อมต่อทาง $($extras -join ', ') ด้วย (ชั่วคราว)" } else { '' })
    (Find 'BtnRemoveExtra').Visibility = if ($extras) { 'Visible' } else { 'Collapsed' }
    $svc = if ($C.Svc) { @{ Running = 'กำลังทำงาน'; Stopped = 'หยุดอยู่'; StartPending = 'กำลังเริ่ม'; StopPending = 'กำลังหยุด' }[$C.Svc] } else { (Find 'StrNoSshd').Text }
    if (-not $svc) { $svc = $C.Svc }
    if ((Find 'SvcLine').Text -ne $svc) { (Find 'SvcLine').Text = $svc; Start-Fade (Find 'SvcLine') 0.35 200 }
    Set-ServiceDot $(if ($C.Svc) { @{ Status = $C.Svc } })
    Add-UiLater {
        param($C)
        $box = Find 'SubnetBox'
        if (-not $box.Items.Count -and $C.Cidr) { [void]$box.Items.Add("$($C.Cidr) (ทั้งวง LAN · แนะนำ)"); $box.SelectedIndex = 0 }
        if (-not (Find 'StaticIpBox').Text -and $C.Lan -ne '-') { (Find 'StaticIpBox').Text = $C.Lan }
    } $C
}

function Start-SubnetChoices {
    if ($script:SubnetJob) { return }
    $script:SubnetJob = Start-UiWork { Get-SshLanIpChoices } -Then {
        param($j)
        $script:SubnetJob = $null
        $box = Find 'SubnetBox'
        if ($j.Error -or -not $j.Result.Count) { return }
        $keep = [string]$box.SelectedItem
        $box.Items.Clear()
        $seen = @{}
        foreach ($item in $j.Result) {
            if (-not $item.Cidr) { continue }
            $label = if ($item.Note) { "$($item.Cidr) ($($item.Note))" } else { [string]$item.Cidr }
            if ($seen.ContainsKey($label)) { continue }
            $seen[$label] = $true
            [void]$box.Items.Add($label)
        }
        $idx = 0
        if ($keep) {
            $keepPrefix = ($keep -split ' ')[0]
            for ($i = 0; $i -lt $box.Items.Count; $i++) {
                $itemStr = [string]$box.Items[$i]
                if ($itemStr -eq $keep -or $itemStr.StartsWith("$keepPrefix ")) { $idx = $i; break }
            }
        }
        $box.SelectedIndex = $idx
    }
}

# everything that is not needed to draw the window: the header's facts first, then the slower helpers, all in workers
function Start-VisibleChrome {
    Add-UiLater {
        (Find 'Footer').Text = "ข้อมูลของโปรแกรม: $(Get-SshLanDataDirectory)"
        Add-Log ((Find 'StrReady').Text + ' ' + $env:COMPUTERNAME)
    }
    Update-Chrome {
        Start-SubnetChoices
        $script:HubJob = Start-UiWork {
            if (Test-SshLanAdmin) { try { Remove-SshLanStaleInviteRule } catch { } }
            # the inventory listener (admin or not, it only answers this LAN)
            try { Start-SshLanInventoryHub } catch { }
            . (Join-Path $Root 'scripts\shortcut.ps1')
            try { Install-SshLanTaskbarShortcut $Root $Id } catch { }
        } @{ Id = $script:SshLanAppUserModelId } {
            param($j)
            $hub = @($j.Result | Where-Object { $_ -and $_.State })[0]
            if ($hub) { $script:SshLanInventoryHub = $hub }
        }
    }
}

function Start-SshLanBusyMotion {
    $bar = Find 'BusyBar'
    $slide = Find 'BusySlide'
    if (-not $bar) { return }
    $bar.Visibility = 'Visible'
    if (-not $slide -or -not [Windows.SystemParameters]::ClientAreaAnimation) { return }
    $track = [Math]::Max(160, [int]$bar.ActualWidth)
    if ($track -lt 40) { $track = 480 }
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.From = -56; $a.To = $track
    $a.Duration = [TimeSpan]::FromSeconds(2.4)
    $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $ease = New-Object Windows.Media.Animation.SineEase
    $ease.EasingMode = 'EaseInOut'
    $a.EasingFunction = $ease
    $slide.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $a)
}

function Stop-SshLanBusyMotion {
    $slide = Find 'BusySlide'
    if ($slide) { $slide.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $null) }
    $bar = Find 'BusyBar'
    if ($bar) { $bar.Visibility = 'Collapsed' }
}

# A question or warning always opens on top of the window the person is in. Without an owner it can open behind the
# app (the map lives inside the main window), and the person is left waiting for a window they cannot see.
function Show-AppMessage([string]$Text, [string]$Buttons = 'OK', [string]$Icon = 'None') {
    $owner = $null
    if ($script:ScanWin -and $script:ScanWin.IsActive) { $owner = $script:ScanWin }
    elseif ($window -and $window.IsLoaded) { $owner = $window }
    if ($owner) { return [Windows.MessageBox]::Show($owner, $Text, 'SSH LAN', $Buttons, $Icon) }
    return [Windows.MessageBox]::Show($Text, 'SSH LAN', $Buttons, $Icon)
}

# a job the person started: one at a time, every line it writes goes to the log as it happens, the window stays free.
# $Work runs in a worker (see job-ui.ps1): it sees the variables in $With and the app's functions, not the window
function Invoke-Logged([scriptblock]$Work, [hashtable]$With = @{}, [scriptblock]$Then = $null) {
    if ($script:Busy) { Show-Problem 'กำลังทำงานก่อนหน้าอยู่ รอให้เสร็จแล้วกดอีกครั้ง'; return }
    $script:Busy = $true
    $script:BusyThen = $Then
    Show-MainTab 'log'
    Start-SshLanBusyMotion
    $window.Cursor = 'AppStarting'
    [void](Start-UiWork $Work $With -Log -Then {
        param($j)
        $window.Cursor = $null
        $script:Busy = $false
        if (-not $script:ScanPs -and -not $script:MapPs) { Stop-SshLanBusyMotion }
        Update-Chrome
        $then = $script:BusyThen; $script:BusyThen = $null
        if ($then) { & $then $j }
    })
}

# the app runs straight from its folder: when VERSION there moves on (a new build was copied in or committed),
# the header button offers to restart onto it; pressed any time, it simply reloads
$script:StartedVersion = Get-SshLanVersion

function Update-SshLanUpdateButton {
    $disk = Get-SshLanVersion
    $b = Find 'BtnUpdate'
    if ($disk -ne $script:StartedVersion) {
        $b.Content = "อัปเดตเป็น v$disk"
        $b.Style = $window.FindResource('PrimaryButton')
        $b.ToolTip = "ในโฟลเดอร์มีเวอร์ชันใหม่ (v$disk) แต่หน้าต่างนี้ยังเป็น v$($script:StartedVersion): กดเพื่อเปิดใหม่"
    } else {
        $b.Content = 'รีเฟรช'
        $b.ClearValue([System.Windows.FrameworkElement]::StyleProperty)
        $b.ToolTip = "เปิดแอปใหม่เพื่อโหลดโค้ดล่าสุดจากโฟลเดอร์นี้ (ตอนนี้ v$disk)"
    }
}

function Restart-SshLanApp {
    if ($script:Busy) { Show-Problem 'รอให้งานที่ทำอยู่เสร็จก่อน แล้วกดอีกครั้ง'; return }
    $exe = Join-Path $root 'SSH LAN.exe'
    # same rights as now: an admin window comes back as admin (Windows asks once)
    $verb = if (Test-SshLanUiAdmin) { @{ Verb = 'RunAs' } } else { @{} }
    try {
        if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe @verb }
        else {
            $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            Start-Process -FilePath $ps -ArgumentList '-NoProfile', '-STA', '-File', ('"' + (Join-Path $PSScriptRoot 'app.ps1') + '"') @verb
        }
    } catch { Add-Log ('[!] เปิดใหม่ไม่ได้: ' + $_.Exception.Message); return }
    $window.Close()
}

function Start-ElevatedApp {
    $exe = Join-Path $root 'SSH LAN.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $root 'SSH LAN Prime Studio.exe' }
    if (-not (Test-Path -LiteralPath $exe)) { Show-Problem (Find 'StrNoExe').Text; return }
    # Windows' own question answered with No is not an error: this window simply stays
    try { Start-Process -FilePath $exe -Verb RunAs } catch { Add-Log '[!] ยังไม่ได้เปิดแบบผู้ดูแล (ยกเลิกในหน้าต่างของ Windows)'; return }
    $window.Close()
}

(Find 'Minimize').Add_Click({ $window.WindowState = 'Minimized' })
(Find 'Maximize').Add_Click({ $window.WindowState = $(if ($window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }) })
$window.Add_StateChanged({
    $max = $window.WindowState -eq 'Maximized'
    # Windows lets a maximised window hang over the screen edge by its border: keep our own edge inside
    (Find 'MainCard').Margin = $(if ($max) { '7' } else { '0' })
    (Find 'Maximize').Content = [string][char]$(if ($max) { 0xE923 } else { 0xE922 })
    (Find 'Maximize').ToolTip = $(if ($max) { 'คืนขนาดเดิม' } else { 'ขยายเต็มจอ' })
})
(Find 'CloseWindow').Add_Click({ $window.Close() })
(Find 'BtnAdmin').Add_Click({ Start-ElevatedApp })
(Find 'BtnUpdate').Add_Click({ Restart-SshLanApp })
(Find 'BtnRefresh').Add_Click({
    (Find 'BtnRefresh').IsEnabled = $false
    Update-Chrome {
        (Find 'BtnRefresh').IsEnabled = $true
        Add-Log "อัปเดตสถานะแล้ว: IP ในบ้าน = $((Find 'IpLine').Text) | บริการ SSH = $((Find 'SvcLine').Text)"
    }
})

(Find 'BtnPrimary').Add_Click({
    if (Test-UiServer) {
        if (-not (Test-AdminOrOffer 'เปิดรับ SSH')) { return }
        $raw = [string](Find 'SubnetBox').SelectedItem
        $sn = if ($raw -match '^(\d+\.\d+\.\d+\.\d+(?:/\d+)?)') { $Matches[1] } else { $null }
        if (-not $sn) { Show-Problem 'เลือกวง IP ที่อนุญาตก่อน'; return }
        Invoke-Logged {
            Add-Log "กำลังเปิดรับ SSH (อนุญาต: $sn)..."
            Invoke-SshLanHarden -SubnetIn $sn
        } @{ sn = $sn }
    } else {
        Invoke-Logged {
            Add-Log "กำลังตั้งค่าเครื่องนี้เพื่อเชื่อมต่อไปยังเซิร์ฟเวอร์..."
            Repair-ThisClient
        }
    }
})

(Find 'BtnTest').Add_Click({
    Invoke-Logged {
        if (Test-SshLanIsServer) {
            Add-Log "กำลังตรวจสอบความพร้อมของเซิร์ฟเวอร์ SSH..."
            $svc = Get-Service sshd -ErrorAction SilentlyContinue
            if (-not $svc) {
                Add-Log " [!] ไม่พบบริการ OpenSSH Server (sshd)"
                return
            }
            if ($svc.Status -ne 'Running') {
                Add-Log " [!] บริการ sshd มีสถานะ: $($svc.Status) (กดปุ่ม 'เปิดรับ SSH' เพื่อเริ่มบริการ)"
                return
            }
            Add-Log " [✓] บริการ sshd: กำลังทำงานปกติ (Running)"
            $bad = 0

            $listen = Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction SilentlyContinue
            if ($listen) {
                Add-Log " [✓] พอร์ต 22: เปิดรับการเชื่อมต่อแล้ว (Listening)"
            } else {
                Add-Log " [!] พอร์ต 22: ยังไม่พบการรับฟังการเชื่อมต่อ"; $bad++
            }

            $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
            if ($rule -and $rule.Enabled -eq 'True') {
                $addrs = @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object {
                        "$_" -replace '/255\.255\.255\.0$', '/24' -replace '/255\.255\.255\.255$', '/32' })
                Add-Log " [✓] ไฟร์วอลล์ (sshd-lan): อนุญาตการเชื่อมต่อจาก $($addrs -join ', ')"
                $single = @($addrs | Where-Object { $_ -match '/32$' -or $_ -notmatch '/' })
                if ($single.Count -eq $addrs.Count) {
                    Add-Log "     หมายเหตุ: อนุญาตเฉพาะเครื่อง $($addrs -join ', ') เท่านั้น เครื่องอื่นในบ้านจะต่อไม่ได้ (เลือก 'ทั้งวง LAN' แล้วกด 'เปิดรับ SSH' ถ้าต้องการให้ทุกเครื่องเข้าได้)"
                }
            } else {
                Add-Log " [!] ไฟร์วอลล์: ยังไม่ได้เปิดรับ (กดปุ่ม 'เปิดรับ SSH' เพื่อตั้งค่าไฟร์วอลล์)"; $bad++
            }

            # prove it end to end: log in to this PC's LAN address with a key from this PC, the way another machine would
            $lan = Get-SshLanPrimaryLanIp
            $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
            $keys = @(Get-ChildItem -LiteralPath (Join-Path $env:USERPROFILE '.ssh') -Filter '*.pub' -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.FullName.Substring(0, $_.FullName.Length - 4) } | Where-Object { Test-Path -LiteralPath $_ })
            if ($lan -and (Test-Path $ssh) -and $keys) {
                $okKey = $null
                foreach ($k in $keys) {
                    [void](Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', $k, "$env:USERNAME@$lan", 'exit'))
                    if ($global:SshLanNativeExit -eq 0) { $okKey = $k; break }
                }
                if ($okKey) {
                    Add-Log " [✓] ล็อกอินจริงด้วยกุญแจได้: ssh $env:USERNAME@$lan (กุญแจ $(Split-Path -Leaf $okKey))"
                } else {
                    Add-Log " [!] ล็อกอินเข้า $env:USERNAME@$lan ด้วยกุญแจในเครื่องนี้ไม่ได้ — กด 'เปิดรับ SSH' อีกครั้งเพื่อใส่กุญแจของเครื่องนี้"; $bad++
                }
            } elseif (-not $keys) {
                Add-Log " [i] ข้ามการล็อกอินจริง: เครื่องนี้ยังไม่มีกุญแจใน .ssh"
            }

            Add-Log " ฝั่งเครื่องอื่น: ใช้ IP $lan (ไม่ใช่ IP ของการ์ด VirtualBox/VMware) และกุญแจของเครื่องนั้นต้องถูกเพิ่มด้วยปุ่ม 'เพิ่มกุญแจเครื่องอื่น'"
            if ($bad) { Add-Log " สรุป: ยังมี $bad จุดต้องแก้ (ดูบรรทัด [!] ด้านบน)" }
            else { Add-Log " สรุป: เซิร์ฟเวอร์พร้อมให้เครื่องอื่นในบ้านเชื่อมต่อเข้ามาได้แล้ว" }
        } else {
            $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
            if (-not (Test-Path $ssh)) { throw $noSsh }
            $alias = (Get-SshLanSettings).hostAlias
            Add-Log "กำลังทดสอบเชื่อมต่อไปยังเซิร์ฟเวอร์ SSH ($alias)..."
            $out = @(Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6', $alias, 'hostname') 12000 -WithError)
            if ($global:SshLanNativeExit -eq 0) {
                Add-Log " [✓] เชื่อมต่อสำเร็จ! เซิร์ฟเวอร์ตอบกลับ: $(($out | Out-String).Trim())"
            } else {
                Add-Log " [!] เชื่อมต่อไม่สำเร็จ: $(($out | Out-String).Trim())"
                Add-Log " คำแนะนำ: ตรวจสอบว่าเปิดเครื่องเซิร์ฟเวอร์และกดปุ่ม 'เปิดรับ SSH' แล้วหรือยัง"
            }
        }
    } @{ noSsh = (Find 'StrNoSsh').Text }
})

$btnAddClient = Find 'BtnAddClient'
if ($btnAddClient) {
    # the dialog shows this PC's own key to send (copy or a .pub file for Blip) and takes the other PC's key
    $btnAddClient.Add_Click({
        Start-KeyExchange
    })
}

(Find 'StaticIpBox').Add_TextChanged({
    $box = Find 'StaticIpBox'
    $box.Tag = if ($box.Text.Trim() -match '^(\d{1,3}|\d{1,3}(\.\d{1,3}){3})$') { $null } else { 'invalid' }
})

(Find 'BtnStaticIp').Add_Click({
    if (-not (Test-AdminOrOffer 'ตั้งเลข IP')) { return }
    $ip = (Find 'StaticIpBox').Text.Trim()
    if ((Find 'StaticIpBox').Tag -eq 'invalid' -or -not $ip) { Show-Problem 'เลข IP ไม่ถูกต้อง: พิมพ์เลขเต็ม เช่น 192.0.2.50 หรือเฉพาะตัวท้าย เช่น 50'; (Find 'StaticIpBox').Focus() | Out-Null; return }
    $extra = @((Find 'ExtraIpBox').Text -split '[,\s]+' | Where-Object { $_ })
    # machines that saved the old address lose this PC the moment it changes: say so before, offer the way to keep them
    $cur = if ($script:Chrome -and $script:Chrome.Lan -ne '-') { $script:Chrome.Lan } else { '' }
    $want = if ($ip -match '^\d{1,3}$' -and $cur) { (($cur -split '\.')[0..2] -join '.') + ".$ip" } else { $ip }
    if ($cur -and $want -and $want -ne $cur -and -not $extra) {
        $last = ($cur -split '\.')[-1]
        $ask = Show-AppMessage ("เครื่องที่บันทึก $cur ไว้ (SSH, แชร์ไฟล์, Remote Desktop) จะต่อเข้าเครื่องนี้ไม่ได้ จนกว่าจะเปลี่ยนไปใช้ $want`n`nถ้าอยากให้ยังต่อได้ระหว่างนี้ ให้กด ไม่ แล้วใส่ $last ในช่อง 'IP เดิมที่ยังให้ต่อเข้ามาได้'`n`nเปลี่ยนเป็น $want เลยไหม") 'YesNo' 'Warning'
        if ($ask -ne 'Yes') { (Find 'ExtraIpBox').Text = $last; (Find 'ExtraIpBox').Focus() | Out-Null; return }
    }
    Invoke-Logged {
        Add-Log ("กำลังตั้งเลข IP คงที่เป็น $ip" + $(if ($extra) { " และเก็บ $($extra -join ', ') ไว้ชั่วคราว" } else { '' }) + ' ...')
        & (Join-Path $Root 'scripts\ssh-lan\set-lan-ip.ps1') -Ip $ip -Extra $extra
        Add-Log ' [✓] ตั้งเลข IP คงที่สำเร็จ'
    } @{ ip = $ip; extra = $extra }
})

(Find 'BtnRemoveExtra').Add_Click({
    if (-not (Test-AdminOrOffer 'เอา IP ชั่วคราวออก')) { return }
    Invoke-Logged {
        Add-Log 'กำลังเอา IP ชั่วคราวออก...'
        & (Join-Path $Root 'scripts\ssh-lan\set-lan-ip.ps1') -RemoveExtra
        if (@(Get-SshLanExtraIps).Count) { throw "ยังเหลือ IP ชั่วคราว: $((Get-SshLanExtraIps) -join ', ')" }
        Add-Log ' [✓] เอา IP ชั่วคราวออกแล้ว'
    } @{} { param($j) if (-not $j.Error) { (Find 'ExtraIpBox').Text = '' } }
})

(Find 'BtnDhcp').Add_Click({
    if (-not (Test-AdminOrOffer 'คืนเป็น IP อัตโนมัติ')) { return }
    Invoke-Logged {
        Add-Log 'กำลังคืนเป็นเลข IP อัตโนมัติ (DHCP)...'
        & (Join-Path $Root 'scripts\ssh-lan\set-lan-ip.ps1') -Dhcp
        Add-Log ' [✓] คืนเป็น IP อัตโนมัติแล้ว'
    }
})

(Find 'BtnPair').Add_Click({
    $target = (Find 'PairBox').Text.Trim()
    $both = [bool](Find 'PairBoth').IsChecked
    Invoke-Logged {
        if (-not $target) { Show-SshLanFoundHosts; $Out.Found = @($script:FoundSshHosts); return }
        Add-Log "กำลังจับคู่กับ $target ..."
        Invoke-SshLanPair -Target $target -Both:$both
    } @{ target = $target; both = $both } {
        param($j)
        # scan found a machine: put it in the box so the next press pairs with it
        $found = @($j.Out.Found | Where-Object { $_ })
        if ($found.Count -lt 1 -or (Find 'PairBox').Text.Trim()) { return }
        $who = $settings.serverUser
        if (-not $who) { $who = $env:USERNAME }
        (Find 'PairBox').Text = "$who@$($found[0])"
        (Find 'PairBoth').IsChecked = $true
        Add-Log "ใส่ $who@$($found[0]) ในช่องให้แล้ว (แก้ชื่อผู้ใช้ได้) กด 'จับคู่เครื่อง' อีกครั้ง แล้วใส่รหัสผ่านของเครื่องนั้นในหน้าต่างที่เปิดขึ้น"
    }
})

# one touch: open the invite link (15 min) and say what to do on the other machine
(Find 'BtnConnect').Add_Click({
    if (-not (Test-AdminOrOffer 'เชื่อมเครื่องอื่นด้วยลิงก์เชิญ')) { return }
    Show-ScanWindow
    $tell = {
        $link = "$($script:Invite.Url)join.cmd"
        try { [Windows.Clipboard]::SetText($link) } catch { }
        Show-MainTab 'log'
        Add-Log 'เชื่อมเครื่องอื่น: ทำตามนี้ที่เครื่องนั้น (คัดลอกลิงก์ให้แล้ว วางส่ง LINE/แชทได้เลย)'
        Add-Log "  1. เปิดลิงก์  $link  ในเบราว์เซอร์ แล้วเปิดไฟล์ join.cmd ที่โหลดมา (กดอนุญาตผู้ดูแล)"
        Add-Log "  2. ตรวจว่ารหัสยืนยันบนหน้าจอเครื่องนั้นตรงกับ $($script:Invite.ConfirmCode)"
        Add-Log '  3. รอสักครู่ เครื่องนี้จะจับคู่กลับให้เอง เสร็จแล้วใช้ ssh ชื่อเครื่อง ได้ทั้งสองทาง'
        Add-Log "  (เครื่อง Linux/macOS: curl -fsS $($script:Invite.Url)join.sh | sh)"
    }
    if ($script:Invite) { & $tell } else { Start-ScanInvite $tell }
})

. (Join-Path $PSScriptRoot 'scan-ui.ps1')
. (Join-Path $PSScriptRoot 'audit-ui.ps1')
. (Join-Path $PSScriptRoot 'topology-ui.ps1')
. (Join-Path $PSScriptRoot 'key-ui.ps1')
(Find 'BtnLanScan').Add_Click({ Show-ScanWindow })
(Find 'BtnMap').Add_Click({ Show-MainTab 'map' })
(Find 'TabMap').Add_Click({ Show-MainTab 'map' })
(Find 'TabLog').Add_Click({ Show-MainTab 'log' })
# which buttons this PC gets is known before the window shows, so nothing jumps afterwards
Set-ChromeRole
# the map is the first thing the window shows
Show-MapWindow @() (Find 'MapHost')

(Find 'BtnRemove').Add_Click({
    if (-not (Test-UiServer)) { return }
    if (-not (Test-AdminOrOffer 'ปิดการรับ SSH')) { return }
    $ask = Show-AppMessage ((Find 'StrAskRemove').Text) 'YesNo' 'Warning'
    if ($ask -ne 'Yes') { return }
    Invoke-Logged {
        Add-Log "กำลังปิดการรับ SSH บนเครื่องนี้..."
        Invoke-SshLanRemove
        Add-Log " [✓] ปิดบริการ SSH และลบกฎไฟร์วอลล์เรียบร้อยแล้ว"
    } @{} { if ($script:MapWin -and $script:MapDevices) { Start-MapRefresh @($script:MapDevices) } }
})

# F5 = scan again, wherever the focus is
$window.Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'F5') { $e.Handled = $true; Show-MainTab 'map'; Start-MapRefresh @() } })

$window.Add_Closed({
    # the window is gone from the screen by now; closing the link and its firewall rule no longer keeps anyone waiting
    $script:UiClosed = $true
    foreach ($t in $script:UpdateTimer, $script:ToastTimer, $script:UiPump, $script:InviteTimer) { try { if ($t) { $t.Stop() } } catch { } }
    foreach ($i in $script:Invite, $script:InviteClosing) { try { if ($i) { Stop-SshLanInviteServer $i } } catch { } }
    $script:Invite = $null
    try { Stop-SshLanInventoryHub } catch { }
})
$window.Add_Loaded({
    # never larger than the screen it opens on (the default size suits 1080p and up)
    $area = [System.Windows.SystemParameters]::WorkArea
    if ($window.Width -gt $area.Width - 20) { $window.Width = $area.Width - 20; $window.Left = $area.Left + 10 }
    if ($window.Height -gt $area.Height - 20) { $window.Height = $area.Height - 20; $window.Top = $area.Top + 10 }
    # native icons so the taskbar pill is not blank when hosted under powershell.exe
    try {
        $icoFile = Join-Path $root 'assets\ssh-lan.ico'
        if (Test-Path -LiteralPath $icoFile) {
            Add-Type -AssemblyName System.Drawing
            $hwnd = [IntPtr](New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
            $script:SshLanNativeIcon = New-Object System.Drawing.Icon($icoFile, 256, 256)
            [void][SshLanWindowIdentity]::SendMessage($hwnd, [SshLanWindowIdentity]::WM_SETICON, [IntPtr]1, $script:SshLanNativeIcon.Handle)
            $small = New-Object System.Drawing.Icon($icoFile, 16, 16)
            $script:SshLanNativeIconSmall = $small
            [void][SshLanWindowIdentity]::SendMessage($hwnd, [SshLanWindowIdentity]::WM_SETICON, [IntPtr]0, $small.Handle)
        }
    } catch { }
    Update-SshLanUpdateButton
    $script:UpdateTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
    $script:UpdateTimer.Interval = [TimeSpan]::FromSeconds(10)
    $script:UpdateTimer.Add_Tick({ Update-SshLanUpdateButton })
    $script:UpdateTimer.Start()
    if ($script:ChromeStarted) { return }
    $script:ChromeStarted = $true
    # after the first frame. Not "when idle": the scan's moving bar starts at once, and an app that draws all the time is never idle
    Add-UiLater { Start-VisibleChrome }
})
$window.ShowDialog() | Out-Null
