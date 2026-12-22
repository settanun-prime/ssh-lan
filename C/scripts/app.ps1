param([switch]$Startup, [string]$DataDir = '')
if ($DataDir) { $env:SSH_LAN_DATA_DIR = $DataDir }
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'
$env:COMPlus_gcConcurrent = $null   # the launcher's setting for this process only, not for the programs it starts
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Windows.Forms
. (Join-Path $PSScriptRoot 'ssh-lan-common.ps1')
. (Get-SshLanMainScript)

# On a Windows with .NET 4.8.1 (Windows 11) a tooltip has no end, and the timer WPF keeps for it is so long that its number wraps round: WPF then takes
# it for the next one due and every other timer of the window stands still. The mouse on a button was enough to stop a scan or a pairing half way.
# So a tooltip here goes away by itself after half a minute
[Windows.Controls.ToolTipService]::ShowDurationProperty.OverrideMetadata([Windows.FrameworkElement], [Windows.FrameworkPropertyMetadata]::new(30000))

$root = Get-SshLanPackageRoot
$settings = Get-SshLanSettings
$script:Busy = $false

# compiled once at launch: what is drawn many times over, and the few calls to Windows that PowerShell has no command for
Add-Type -ReferencedAssemblies @('PresentationFramework', 'PresentationCore', 'WindowsBase', 'System.Xaml', [powershell].Assembly.Location) -TypeDefinition ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ui-draw.cs'), [Text.Encoding]::UTF8) + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan\dial.cs')))
[SshLanDraw]::ReadAhead()
[SshLanDraw]::ReadFonts([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan-list.xaml'), [Text.Encoding]::UTF8))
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

# clicks and drawing go ahead of everything the app does in the background, and memory is tidied up in small pieces while something moves
try { [Threading.Thread]::CurrentThread.Priority = 'AboveNormal'; [Runtime.GCSettings]::LatencyMode = 'SustainedLowLatency' } catch { }
function New-Brush([string]$Hex) { [SshLanDraw]::Brush($Hex) }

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
    # and under the buttons of the window the person is in
    if ($script:ConnectWin) { Set-ConnectStatus $Line.Trim() $color }
    $script:LastLine = $Line.Trim()
}

# one line over what the person is looking at, for a few seconds; the log keeps it. Problem = why a click did nothing
function Show-Toast([string]$Text, [bool]$Good) {
    (Find 'ToastText').Text = $Text
    $toast = Find 'Toast'
    $toast.Background = New-Brush $(if ($Good) { '#14301F' } else { '#2E2614' }); $toast.BorderBrush = New-Brush $(if ($Good) { '#4ADE80' } else { '#F5C451' })
    (Find 'ToastText').Foreground = New-Brush $(if ($Good) { '#D6F8E2' } else { '#FDE9B8' })
    $toast.Visibility = 'Visible'
    Start-Fade $toast 0 120
    if (-not $script:ToastTimer) {
        $script:ToastTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
        $script:ToastTimer.Interval = [TimeSpan]::FromSeconds(6)
        $script:ToastTimer.Add_Tick({ $script:ToastTimer.Stop(); (Find 'Toast').Visibility = 'Collapsed' })
    }
    $script:ToastTimer.Stop(); $script:ToastTimer.Start()
}
function Show-Problem([string]$Text) { Add-Log "[!] $Text"; Show-Toast $Text $false }
function Show-Done([string]$Text) { Add-Log " [✓] $Text"; Show-Toast $Text $true }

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
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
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
    foreach ($name in @('BtnRemove', 'IpPanel', 'SubnetBox', 'SubnetLabel')) { (Find $name).Visibility = $(if ($server) { 'Visible' } else { 'Collapsed' }) }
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
        Add-Log "    แก้ง่ายสุด: ใส่ $last ในช่อง 'เลข IP คงที่ใหม่' แล้วกด 'ตั้งเลข IP คงที่' เพื่อใช้เลขเดิมต่อ (เครื่องนั้นไม่ต้องแก้อะไร) หรือแลกกุญแจใหม่ที่ปุ่ม 'เชื่อมเครื่องอื่น' เพื่อให้เขาได้เลขใหม่"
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
        # filled at the start, and again when this PC moves to another network: the old choices would let in the wrong machines
        if (-not $box.Items.Count -and $C.Cidr) { [void]$box.Items.Add("$($C.Cidr) (ทั้งวง LAN · แนะนำ)"); $box.SelectedIndex = 0 }
        elseif ($C.Cidr -and $script:ChromeCidr -and $C.Cidr -ne $script:ChromeCidr) { $box.Items.Clear(); [void]$box.Items.Add("$($C.Cidr) (ทั้งวง LAN · แนะนำ)"); $box.SelectedIndex = 0; Start-SubnetChoices }
        if ($C.Cidr) { $script:ChromeCidr = $C.Cidr }
        $ipBox = Find 'StaticIpBox'
        if ((-not $ipBox.Text -or $ipBox.Text -eq $script:ChromeLan) -and $C.Lan -ne '-') { $ipBox.Text = $C.Lan; $script:ChromeLan = $C.Lan }
    } $C
}

function Start-SubnetChoices {
    if ($script:SubnetJob) { return }
    $script:SubnetJob = Start-UiWork { Get-SshLanIpChoices } -Then {
        param($j)
        $script:SubnetJob = $null
        if (-not $j.Error -and $j.Result.Count) { Add-UiLater { param($Found) Show-SubnetChoices $Found } $j.Result }
    }
}

function Show-SubnetChoices($Found) {
    $box = Find 'SubnetBox'
    $keep = [string]$box.SelectedItem
    $box.Items.Clear()
    $seen = @{}
    foreach ($item in $Found) {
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
            Update-SshLanLauncher $Root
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
    if ($bar.Visibility -eq 'Visible') { return }
    $bar.Visibility = 'Visible'
    if (-not [Windows.SystemParameters]::ClientAreaAnimation) { return }
    [SshLanDraw]::Slide((Find 'BusySlide'), -56, $(if ($bar.ActualWidth -gt 160) { $bar.ActualWidth } else { 480 }), 2.4)
}

function Stop-SshLanBusyMotion {
    [SshLanDraw]::StopSlide((Find 'BusySlide'), -56)
    (Find 'BusyBar').Visibility = 'Collapsed'
}

# A question or warning always opens on top of the window the person is in. Without an owner it can open behind the
# app (the map lives inside the main window), and the person is left waiting for a window they cannot see.
function Show-AppMessage([string]$Text, [string]$Buttons = 'OK', [string]$Icon = 'None') {
    $owner = @($script:AuditWin, $script:ConnectWin, $window | Where-Object { $_ -and $_.IsLoaded -and $_.IsActive })[0]
    if (-not $owner -and $window -and $window.IsLoaded) { $owner = $window }
    if ($owner) { return [Windows.MessageBox]::Show($owner, $Text, 'SSH LAN', $Buttons, $Icon) }
    return [Windows.MessageBox]::Show($Text, 'SSH LAN', $Buttons, $Icon)
}

# a job the person started: one at a time, every line it writes goes to the log as it happens, the window stays free.
# $Work runs in a worker (see job-ui.ps1): it sees the variables in $With and the app's functions, not the window.
# -Stay = the map stays in view and the last line is shown over it (for jobs that say one thing); -CanStop = the person may stop it
function Invoke-Logged([scriptblock]$Work, [hashtable]$With = @{}, [scriptblock]$Then = $null, [switch]$Stay, [switch]$CanStop) {
    if ($script:Busy) { Show-Problem 'กำลังทำงานก่อนหน้าอยู่ รอให้เสร็จแล้วกดอีกครั้ง'; return }
    $script:Busy = $true
    $script:BusyThen = $Then
    $script:BusyStay = [bool]$Stay; $script:BusyCanStop = [bool]$CanStop
    if (-not $Stay) { Show-MainTab 'log' }
    Start-SshLanBusyMotion
    $window.Cursor = 'AppStarting'
    (Find 'BtnStop').Visibility = $(if ($CanStop) { 'Visible' } else { 'Collapsed' }); (Find 'BtnStop').IsEnabled = $true
    $script:BusyJob = Start-UiWork $Work $With -Log -Then {
        param($j)
        $window.Cursor = $null
        $script:Busy = $false; $script:BusyJob = $null
        (Find 'BtnStop').Visibility = 'Collapsed'
        if (-not $script:MapPs) { Stop-SshLanBusyMotion }
        Update-Chrome
        $then = $script:BusyThen; $script:BusyThen = $null
        if ($then) { & $then $j }
        if ($script:BusyStay -and $script:LastLine) { Show-Toast ($script:LastLine -replace '^\[(!|✓)\]\s*', '') ($script:LastLine -notmatch '^\[!\]') }
    }
}

# the app runs straight from its folder: when VERSION there moves on (a new build was copied in or committed),
# a button in the header offers to restart onto it
$script:StartedVersion = Get-SshLanVersion

function Update-SshLanUpdateButton {
    $disk = Get-SshLanVersion
    $b = Find 'BtnUpdate'
    if (-not $disk) { return }
    if ($disk -ne $script:StartedVersion) {
        $b.Content = "อัปเดตเป็น v$disk"
        $b.Visibility = 'Visible'
        $b.ToolTip = "ในโฟลเดอร์มีเวอร์ชันใหม่ (v$disk) แต่หน้าต่างนี้ยังเป็น v$($script:StartedVersion): กดเพื่อเปิดใหม่"
    } else { $b.Visibility = 'Collapsed' }
}

# a new window of this app: the .exe, or the script itself where nobody built one. An administrator's window starts with a clean
# environment, so a data folder of the person's own is handed over by name
function Open-SshLanApp([switch]$Admin) {
    $verb = if ($Admin) { @{ Verb = 'RunAs' } } else { @{} }
    $exe = @('SSH LAN.exe', 'SSH LAN Prime Studio.exe' | ForEach-Object { Join-Path $root $_ } | Where-Object { Test-Path -LiteralPath $_ })[0]
    $data = if ($env:SSH_LAN_DATA_DIR) { @(('"' + $env:SSH_LAN_DATA_DIR.TrimEnd('\') + '"')) } else { @() }
    if ($exe) {
        if ($data) { Start-Process -FilePath $exe -ArgumentList (@('--data-dir') + $data) @verb } else { Start-Process -FilePath $exe @verb }
        return
    }
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $say = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $PSScriptRoot 'app.ps1') + '"'))
    if ($data) { $say += @('-DataDir') + $data }
    $env:COMPlus_gcConcurrent = '1'   # as launcher.cs does, and says why
    try { Start-Process -FilePath $ps -ArgumentList $say @verb } finally { $env:COMPlus_gcConcurrent = $null }
}

function Restart-SshLanApp {
    if ($script:Busy) { Show-Problem 'รอให้งานที่ทำอยู่เสร็จก่อน แล้วกดอีกครั้ง'; return }
    # same rights as now: an admin window comes back as admin (Windows asks once)
    try { Open-SshLanApp -Admin:(Test-SshLanUiAdmin) } catch { Add-Log ('[!] เปิดใหม่ไม่ได้: ' + $_.Exception.Message); return }
    $window.Close()
}

function Start-ElevatedApp {
    # Windows' own question answered with No is not an error: this window simply stays
    try { Open-SshLanApp -Admin } catch { Add-Log '[!] ยังไม่ได้เปิดแบบผู้ดูแล (ยกเลิกในหน้าต่างของ Windows)'; return }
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
(Find 'BtnStop').Add_Click({ (Find 'BtnStop').IsEnabled = $false; Add-Log 'กำลังหยุดงานที่ทำอยู่...'; Stop-UiWork $script:BusyJob })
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
                foreach ($wide in @(Get-SshLanOpenSshRules)) { Add-Log " [!] ไฟร์วอลล์: ยังมีกฎ '$($wide.Name)' ที่ให้ทุกคนเข้าพอร์ต 22 (กด 'เปิดรับ SSH' อีกครั้งเพื่อปิดกฎนั้น)"; $bad++ }
            } else {
                Add-Log " [!] ไฟร์วอลล์: ยังไม่ได้เปิดรับ (กดปุ่ม 'เปิดรับ SSH' เพื่อตั้งค่าไฟร์วอลล์)"; $bad++
            }

            # prove it end to end: log in to this PC's LAN address with a key from this PC, the way another machine would
            $lan = Get-SshLanPrimaryLanIp
            $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
            $keys = @(Get-ChildItem -LiteralPath (Join-Path $env:USERPROFILE '.ssh') -Filter '*.pub' -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.FullName.Substring(0, $_.FullName.Length - 4) } | Where-Object { Test-Path -LiteralPath $_ })
            $me = Get-SshLanLoginName
            if ($lan -and (Test-Path $ssh) -and $keys) {
                $okKey = $null
                foreach ($k in $keys) {
                    [void](Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', $k, "$me@$lan", 'exit'))
                    if ($global:SshLanNativeExit -eq 0) { $okKey = $k; break }
                }
                if ($okKey) {
                    Add-Log " [✓] ล็อกอินจริงด้วยกุญแจได้: ssh $me@$lan (กุญแจ $(Split-Path -Leaf $okKey))"
                } else {
                    Add-Log " [!] ล็อกอินเข้า $me@$lan ด้วยกุญแจในเครื่องนี้ไม่ได้ — กด 'เปิดรับ SSH' อีกครั้งเพื่อใส่กุญแจของเครื่องนี้"; $bad++
                }
            } elseif (-not $keys) {
                Add-Log " [i] ข้ามการล็อกอินจริง: เครื่องนี้ยังไม่มีกุญแจใน .ssh"
            }

            Add-Log " ฝั่งเครื่องอื่น: ใช้ IP $lan (ไม่ใช่ IP ของการ์ด VirtualBox/VMware) และกุญแจของเครื่องนั้นต้องถูกเพิ่มที่ปุ่ม 'เชื่อมเครื่องอื่น' (แลกกุญแจ)"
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

(Find 'BtnConnect').Add_Click({ Show-ConnectWindow 'invite' })
(Find 'BtnDiscover').Add_Click({
    if (-not (Test-AdminOrOffer 'ให้เครื่องอื่นมองเห็นเครื่องนี้')) { return }
    if ((Show-AppMessage 'ตั้งเครือข่ายนี้เป็นส่วนตัว (Private) และเปิด Network Discovery / แชร์ไฟล์ / ping ให้เครื่องในวง LAN เดียวกันหรือไม่' 'YesNo' 'Question') -ne 'Yes') { return }
    Invoke-Logged { Invoke-SshLanDiscoverable }
})

. (Join-Path $PSScriptRoot 'audit-ui.ps1')
. (Join-Path $PSScriptRoot 'topology-ui.ps1')
. (Join-Path $PSScriptRoot 'device-ui.ps1')
. (Join-Path $PSScriptRoot 'key-ui.ps1')
. (Join-Path $PSScriptRoot 'connect-ui.ps1')
(Find 'TabMap').Add_Click({ Show-MainTab 'map' })
(Find 'TabLog').Add_Click({ Show-MainTab 'log' })
# which buttons this PC gets is known before the window shows, so nothing jumps afterwards
Set-ChromeRole
# the map is the first thing the window shows
Show-MapWindow @() (Find 'MapHost')
# the first cable takes up to 0.2 s to get ready on a slow PC and needs no fonts, so it is done while nothing is on screen yet
& $script:MapWarm 'edge'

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
$window.Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'F5') { $e.Handled = $true; Show-MainTab 'map'; Start-MapScan } })

# closing in the middle of a change (address, SSH server, firewall) would leave this PC half set up: ask first
$window.Add_Closing({
    param($s, $e)
    if (-not (($script:Busy -and -not $script:BusyCanStop) -or $script:MapActPs -or $script:AuditActPs -or $script:MapSudoProc -or $script:AuditSudoProc -or $script:AuditProbing)) { return }
    if ((Show-AppMessage "กำลังเปลี่ยนการตั้งค่าอยู่ ปิดตอนนี้อาจค้างครึ่งทาง`n`nปิดเลยไหม (แนะนำให้รอจนเสร็จ)" 'YesNo' 'Warning') -ne 'Yes') { $e.Cancel = $true }
})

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
    # the header's facts (address, service) follow what happens on this PC by themselves: every 30 s while someone is looking
    $script:UpdateTimer.Add_Tick({ Update-SshLanUpdateButton; $script:Beat++; if ($script:Beat % 3 -eq 0 -and $window.IsActive -and -not $script:Busy) { Update-Chrome } })
    $script:UpdateTimer.Start()
    if ($script:ChromeStarted) { return }
    $script:ChromeStarted = $true
    # after the first frame. Not "when idle": the scan's moving bar starts at once, and an app that draws all the time is never idle
    Add-UiLater { Start-VisibleChrome }
})
# the last resort: an error nobody expected in a button or a timer is said and the window stays. Without this it would take the app down
$window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    $e.Handled = $true
    try { Restart-UiTimers } catch { }
    try {
        $x = $e.Exception; while ($x.InnerException) { $x = $x.InnerException }
        $at = if ($x.ErrorRecord) { " ($(Split-Path -Leaf "$($x.ErrorRecord.InvocationInfo.ScriptName)"):$($x.ErrorRecord.InvocationInfo.ScriptLineNumber))" } else { '' }
        Add-Log "[!] เกิดข้อผิดพลาดที่ไม่คาดไว้: $($x.Message)$at"
        Show-Toast $x.Message $false
    } catch { }
})
$window.ShowDialog() | Out-Null
