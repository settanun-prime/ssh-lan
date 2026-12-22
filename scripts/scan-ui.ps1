# LAN scanner window, dot-sourced by app.ps1: lists every device on the router's network (cable and Wi-Fi)
# and acts on the selected one. Uses app.ps1's $window, $markup, $root, Add-Log and Invoke-Logged.
$script:ScanWin = $null

function Find-Scan([string]$Name) { $script:ScanWin.FindName($Name) }

# says it under the table, where the person is looking, and keeps it in the log
function Show-ScanProblem([string]$Text) { Add-Log "[!] $Text" }

function Get-ScanSelected {
    $row = (Find-Scan 'HostGrid').SelectedItem
    if (-not $row) { Show-ScanProblem 'เลือกเครื่องในตารางก่อน' }
    return $row
}

function Get-ScanUser($Row) {
    $user = (Find-Scan 'UserBox').Text.Trim()
    if (-not $user -and $Row.User) { $user = $Row.User }
    if ($user -notmatch '^[A-Za-z0-9._-]+$') { Show-ScanProblem 'ใส่ชื่อผู้ใช้ของเครื่องนั้นก่อน (ช่อง "ผู้ใช้" ใต้ตาราง)'; (Find-Scan 'UserBox').Focus() | Out-Null; return $null }
    return $user
}

# Host alias when the machine is paired, otherwise user@address
function Get-ScanTarget($Row) {
    if ($Row.Alias) { return $Row.Alias }
    $user = Get-ScanUser $Row
    if ($user) { return "$user@$($Row.Ip)" }
}

# the buttons that act on one machine are only on while one is chosen
function Update-ScanActions {
    $on = $null -ne (Find-Scan 'HostGrid').SelectedItem
    foreach ($b in 'BtnSsh', 'BtnDiagnose', 'BtnPairHost', 'BtnRdp', 'BtnWeb', 'BtnShare', 'BtnWake', 'BtnCopy', 'BtnRun', 'BtnRestart', 'BtnShutdown') { (Find-Scan $b).IsEnabled = $on }
}

# new rows in the table: the chosen machine stays chosen and the list does not jump back to the top
function Set-ScanRows([object[]]$Rows) {
    $grid = Find-Scan 'HostGrid'
    $keep = [string]$(if ($grid.SelectedItem) { $grid.SelectedItem.Ip })
    $grid.ItemsSource = @($Rows)
    if ($keep) { foreach ($r in @($Rows)) { if ($r.Ip -eq $keep) { $grid.SelectedItem = $r; break } } }
}

function Start-LanScan {
    if ($script:ScanPs) { return }
    $range = (Find-Scan 'RangeBox').Text.Trim()
    # a typing mistake is said at once, not after the scan has started
    if ($range) { try { [void](Get-SshLanScanTargets $range) } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; (Find-Scan 'ScanStatus').Text = "[!] $($e.Message)"; (Find-Scan 'RangeBox').Tag = 'invalid'; return } }
    (Find-Scan 'RangeBox').Tag = $null
    (Find-Scan 'BtnScan').IsEnabled = $false
    (Find-Scan 'ScanStatus').Text = 'กำลังสแกน...'
    Start-SshLanBusyMotion
    $script:ScanStarted = Get-Date
    # the range goes in by name after the app's files are loaded: ssh-lan.ps1 has a -Range of its own, which used to empty it
    $script:ScanPs = Start-UiWork { Find-SshLanLanDevices $ScanRange { param($r) Send-Ui 'rows' $r } } @{ ScanRange = $range } {
        param($j)
        $script:ScanPs = $null
        if ($script:ScanTimer) { $script:ScanTimer.Stop() }
        if (-not $script:Busy -and -not $script:MapPs) { Stop-SshLanBusyMotion }
        if (-not $script:ScanWin) { return }
        (Find-Scan 'BtnScan').IsEnabled = $true
        if ($j.Error) { (Find-Scan 'ScanStatus').Text = "[!] $($j.Error)"; return }
        Set-ScanRows $j.Result
        $on = @($j.Result | Where-Object { $_.Online }).Count
        $secs = [math]::Round(((Get-Date) - $script:ScanStarted).TotalSeconds, 1)
        (Find-Scan 'ScanStatus').Text = $(if ($j.Result.Count) { "พบ $on เครื่องออนไลน์ จากทั้งหมด $($j.Result.Count) ($secs วินาที)" } else { "ไม่พบเครื่องในช่วงนี้ ($secs วินาที) ตรวจว่าช่วง IP ถูกต้อง และเครื่องนี้ต่ออยู่วงเดียวกัน" })
    } {
        param($Kind, $Data)
        if ($Kind -eq 'rows' -and $script:ScanWin) { $script:ScanSeen = @($Data | Where-Object { $_.Online }).Count; Set-ScanRows $Data }
    }
    $script:ScanSeen = 0
    if (-not $script:ScanTimer) {
        $script:ScanTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
        $script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(500)
        $script:ScanTimer.Add_Tick({
            if (-not $script:ScanWin -or -not $script:ScanPs) { $script:ScanTimer.Stop(); return }
            $secs = [int]((Get-Date) - $script:ScanStarted).TotalSeconds
            (Find-Scan 'ScanStatus').Text = "กำลังสแกน... $secs วินาที" + $(if ($script:ScanSeen) { " · ตอบแล้ว $($script:ScanSeen) เครื่อง กำลังอ่านรายละเอียด" } else { '' })
        })
    }
    $script:ScanTimer.Start()
}

# the table and the map are a cache: this block (worker side) asks where the machine is right now (ARP by MAC, DNS/mDNS by
# name, then its last address) and, for a name pinned to a host key, refuses an address whose key is no longer that machine.
# Sets $ip ('' = do not connect) and says in the log when the address changed or why it is refused
$script:UiResolve = {
    $t = Resolve-SshLanTarget '' $mac $name $lastIp 22 $hostKey
    $ip = [string]$t.Ip
    if (-not $ip) { if ($t.Why) { Add-Log "[!] $($t.Why)" } }
    else {
        if ($ip -ne $lastIp) { Add-Log "ที่อยู่ของ $(if ($name) { $name } else { $lastIp }) ตอนนี้คือ $ip ($($t.How))" }
        if ($t.Why) { Add-Log "  $($t.Why)" }
    }
}

# open an SSH window to a machine, after checking in a worker that something answers there: a window that can only sit
# and time out is not opened, the log says why instead
function Start-SshSession($Row, [string]$User) {
    # a paired row is a name ssh resolves itself (the app keeps it pointed at its machine); only a bare address is resolved here
    Invoke-Logged ([scriptblock]::Create(@"
        if (`$alias) { `$target = `$alias; Add-Log "กำลังเช็คว่า `$alias รับ SSH อยู่ไหม..."; `$why = Get-SshLanAliasNoSshReason `$alias }
        else {
            Add-Log "กำลังหาเครื่อง `$lastIp..."
            $($script:UiResolve)
            if (-not `$ip) { return }
            `$target = "`$user@`$ip"
            `$why = Get-SshLanNoSshReason `$ip
        }
        if (`$why) { Add-Log "[!] `$why"; Add-Log 'กด "ตรวจว่าทำไมเข้าไม่ได้" เพื่อดูว่าติดตรงไหน'; return }
        if (`$target -notmatch '^([A-Za-z0-9._-]+@)?[A-Za-z0-9][A-Za-z0-9.-]*$') { throw 'ชื่อผู้ใช้ไม่ถูกต้อง' }
        `$ssh = Join-Path `$env:SystemRoot 'System32\OpenSSH\ssh.exe'
        Start-Process -FilePath (Join-Path `$env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList '-NoExit', '-NoProfile', '-EncodedCommand', (ConvertTo-SshLanEncodedCommand "& '`$ssh' '`$target'")
        Add-Log " [✓] เปิดหน้าต่าง SSH ไปที่ `$target แล้ว"
"@)) @{ alias = [string]$Row.Alias; mac = [string]$Row.Mac; name = [string]$Row.Name; lastIp = [string]$Row.Ip; hostKey = [string]$Row.HostKey; user = $User }
}

# why can't I get in: walk the path to the machine, one layer at a time
function Start-ReachCheck($Row, [string]$User) {
    Invoke-Logged ([scriptblock]::Create(@"
        Add-Log "ตรวจเส้นทางไปที่ `$lastIp ..."
        $($script:UiResolve)
        if (-not `$ip) { `$ip = `$lastIp }
        Test-SshLanReach `$ip `$user `$alias
"@)) @{ alias = [string]$Row.Alias; mac = [string]$Row.Mac; name = [string]$Row.Name; lastIp = [string]$Row.Ip; hostKey = [string]$Row.HostKey; user = $User }
}

function Open-ScanSsh {
    $row = Get-ScanSelected
    if (-not $row) { return }
    $user = if ($row.Alias) { '' } else { Get-ScanUser $row }
    if (-not $row.Alias -and -not $user) { return }
    Start-SshSession $row $user
}

function Stop-ScanInvite {
    if ($script:InviteTimer) { $script:InviteTimer.Stop() }
    if ($script:ScanWin) {
        (Find-Scan 'InvitePanel').Visibility = 'Collapsed'
        (Find-Scan 'BtnInvite').IsEnabled = $true
    }
    if (-not $script:Invite) { return }
    # the link is dead from this moment; the firewall rule goes a moment later, in a worker
    $script:Invite.State.Stop = $true
    $script:InviteClosing = $script:Invite
    $script:Invite = $null
    [void](Start-UiWork { Stop-SshLanInviteServer $server } @{ server = $script:InviteClosing } { param($j) if ($j.Error) { Add-Log "[!] ปิดกฎไฟร์วอลล์ของลิงก์เชิญไม่สำเร็จ: $($j.Error)" }; $script:InviteClosing = $null })
}

function Start-ScanInvite([scriptblock]$Then = $null) {
    if ($script:InviteJob) { return }
    if (-not (Test-AdminOrOffer 'เปิดลิงก์เชิญเครื่อง')) { return }
    (Find-Scan 'BtnInvite').IsEnabled = $false
    (Find-Scan 'ScanLog').Text = 'กำลังเตรียมลิงก์เชิญ...'
    $script:InviteThen = $Then
    $script:InviteJob = Start-UiWork { Start-SshLanInviteServer -Tailscale:$ts } @{ ts = [bool](Find-Scan 'InviteTs').IsChecked } {
        param($j)
        $script:InviteJob = $null
        $inv = @($j.Result | Where-Object { $_ -and $_.Url })[0]
        if (-not $script:ScanWin) { if ($inv) { $script:Invite = $inv; Stop-ScanInvite }; return }
        if (-not $inv) { (Find-Scan 'BtnInvite').IsEnabled = $true; Show-ScanProblem $(if ($j.Error) { $j.Error } else { 'เปิดลิงก์เชิญไม่สำเร็จ' }); return }
        $script:Invite = $inv
        (Find-Scan 'InviteUrl').Text = "$($inv.Url)join.cmd"
        (Find-Scan 'InviteSh').Text = "curl -fsS $($inv.Url)join.sh | sh"
        (Find-Scan 'InviteCode').Text = $inv.ConfirmCode
        (Find-Scan 'InvitePanel').Visibility = 'Visible'
        Add-Log "เริ่มเชิญแล้ว ลิงก์ใช้ได้ถึง $($inv.Expires.ToString('HH:mm')) รหัสยืนยัน $($inv.ConfirmCode)"
        if (-not $script:InviteTimer) {
            $script:InviteTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
            $script:InviteTimer.Interval = [TimeSpan]::FromMilliseconds(500)
            $script:InviteTimer.Add_Tick({ Step-ScanInvite })
        }
        $script:InviteTimer.Start()
        $then = $script:InviteThen; $script:InviteThen = $null
        if ($then) { & $then }
    }
}

function Step-ScanInvite {
    if (-not $script:Invite) { $script:InviteTimer.Stop(); return }
    $left = $script:Invite.Expires - (Get-Date)
    if ($left.TotalSeconds -le 0) { Stop-ScanInvite; Add-Log 'หมดเวลาเชิญ ปิดลิงก์และไฟร์วอลล์แล้ว'; return }
    (Find-Scan 'InviteLeft').Text = 'เหลือ {0:mm\:ss}' -f $left
    # a pairing already running keeps the next hello in the queue for the next tick
    if ($script:Busy) { return }
    $hello = $null
    if ($script:Invite.Hellos.TryDequeue([ref]$hello)) {
        Invoke-Logged {
            Add-Log "เครื่อง $($hello.hostname) ($($hello.remote)) ติดตั้งเสร็จ กำลังจับคู่..."
            [void](Complete-SshLanJoin $hello -KeyOnly:$keyOnly)
        } @{ hello = $hello; keyOnly = [bool](Find-Scan 'InviteKeyOnly').IsChecked } { if ($script:ScanWin) { Start-LanScan } }
    }
}

function Start-ScanCommand {
    $row = Get-ScanSelected
    if (-not $row) { return }
    $cmd = (Find-Scan 'CmdBox').Text.Trim()
    if (-not $cmd) { Show-ScanProblem 'พิมพ์คำสั่งที่จะรันก่อน เช่น hostname'; (Find-Scan 'CmdBox').Focus() | Out-Null; return }
    $target = Get-ScanTarget $row
    if (-not $target) { return }
    Invoke-Logged {
        Add-Log "รันบน ${who}: $cmd"
        Invoke-SshLanRemote $who $cmd
    } @{ who = $target; cmd = $cmd }
}

function Show-ScanWindow {
    if ($script:ScanWin) { $script:ScanWin.Activate() | Out-Null; return }
    $res = [regex]::Match($markup, '(?s)<Window\.Resources>.*?</Window\.Resources>').Value
    $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan-scan.xaml'), [Text.Encoding]::UTF8).Replace('<!--RESOURCES-->', $res)
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($text))
    try { $script:ScanWin = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Dispose() }
    if ($window.IsLoaded) { $script:ScanWin.Owner = $window }
    if ($window.Icon) { $script:ScanWin.Icon = $window.Icon }
    (Find-Scan 'UserBox').Text = $env:USERNAME

    (Find-Scan 'BtnScan').Add_Click({ Start-LanScan })
    # only on a row: a double-click on a heading or the scroll bar used to open SSH to whatever was chosen
    (Find-Scan 'HostGrid').Add_MouseDoubleClick({ param($s, $e) if ([Windows.Controls.ItemsControl]::ContainerFromElement($s, $e.OriginalSource)) { Open-ScanSsh } })
    (Find-Scan 'HostGrid').Add_SelectionChanged({ Update-ScanActions })
    (Find-Scan 'RangeBox').Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'Return') { $e.Handled = $true; Start-LanScan } })
    (Find-Scan 'CmdBox').Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'Return') { $e.Handled = $true; Start-ScanCommand } })
    $script:ScanWin.Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'F5') { $e.Handled = $true; Start-LanScan } })
    Update-ScanActions
    (Find-Scan 'BtnSsh').Add_Click({ Open-ScanSsh })
    (Find-Scan 'BtnDiagnose').Add_Click({
        $row = Get-ScanSelected
        if (-not $row) { return }
        $user = if ($row.Alias) { $row.User } else { Get-ScanUser $row }
        if (-not $row.Alias -and -not $user) { return }
        Start-ReachCheck $row $user
    })

    (Find-Scan 'BtnPairHost').Add_Click({
        $row = Get-ScanSelected
        if (-not $row) { return }
        $user = Get-ScanUser $row
        if (-not $user) { return }
        Invoke-Logged ([scriptblock]::Create(@"
            Add-Log "กำลังจับคู่กับ `$user@`$lastIp ..."
            $($script:UiResolve)
            if (-not `$ip) { return }
            # joined from a USB package: our key already opens it and it left a hello, so no password is needed
            `$hello = Get-SshLanRemoteHello "`$user@`$ip" `$ip `$os
            if (`$hello) { [void](Complete-SshLanJoin `$hello -KeyOnly:`$keyOnly) }
            else { Invoke-SshLanPair -Target "`$user@`$ip" -Both:`$both -Mac `$mac -Name `$name }
"@)) @{
            mac = [string]$row.Mac; name = [string]$row.Name; lastIp = [string]$row.Ip; hostKey = [string]$row.HostKey; os = [string]$row.Os; user = $user
            both = [bool](Find-Scan 'BothBox').IsChecked; keyOnly = [bool](Find-Scan 'InviteKeyOnly').IsChecked
        } { if ($script:ScanWin) { Start-LanScan } }
    })

    (Find-Scan 'BtnRdp').Add_Click({
        $row = Get-ScanSelected
        if ($row) { Start-Process mstsc.exe "/v:$($row.Ip)" }
    })
    (Find-Scan 'BtnWeb').Add_Click({
        $row = Get-ScanSelected
        if (-not $row) { return }
        $url = if ($row.Ports -contains 80) { "http://$($row.Ip)" } elseif ($row.Ports -contains 443) { "https://$($row.Ip)" } elseif ($row.Ports -contains 8080) { "http://$($row.Ip):8080" } else { "http://$($row.Ip)" }
        Start-Process $url
    })
    (Find-Scan 'BtnShare').Add_Click({
        $row = Get-ScanSelected
        if ($row) { Start-Process explorer.exe "\\$($row.Ip)" }
    })
    (Find-Scan 'BtnWake').Add_Click({
        $row = Get-ScanSelected
        if (-not $row) { return }
        if (-not $row.Mac) { Show-ScanProblem 'ไม่รู้ MAC ของเครื่องนี้ (สแกนตอนเครื่องเปิดอยู่ก่อนหนึ่งครั้ง)'; return }
        Invoke-Logged { Send-SshLanWakeOnLan $wakeMac } @{ wakeMac = [string]$row.Mac }
    })
    (Find-Scan 'BtnCopy').Add_Click({
        $row = Get-ScanSelected
        if ($row) { [Windows.Clipboard]::SetText($row.Ip); Add-Log "คัดลอก $($row.Ip) แล้ว" }
    })

    (Find-Scan 'BtnRun').Add_Click({ Start-ScanCommand })
    foreach ($b in 'BtnRestart', 'BtnShutdown') {
        (Find-Scan $b).Add_Click({
            param($sender)
            $restart = $sender.Name -eq 'BtnRestart'
            $row = Get-ScanSelected
            if (-not $row) { return }
            $target = Get-ScanTarget $row
            if (-not $target) { return }
            $what = if ($restart) { 'รีสตาร์ท' } else { 'ปิด' }
            $ask = Show-AppMessage ("$what เครื่อง $($row.Name) ($($row.Ip)) หรือไม่") 'YesNo' 'Warning'
            if ($ask -ne 'Yes') { return }
            Invoke-Logged { Add-Log "กำลังสั่ง$what $who ..."; Invoke-SshLanPower $who $os -Restart:$restart } @{ what = $what; who = $target; os = [string]$row.Os; restart = $restart }
        })
    }

    (Find-Scan 'BtnDiscover').Add_Click({
        if (-not (Test-AdminOrOffer 'ให้เครื่องอื่นมองเห็นเครื่องนี้')) { return }
        $ask = Show-AppMessage ('ตั้งเครือข่ายนี้เป็น Private และเปิด Network Discovery / แชร์ไฟล์ / ping ให้เครื่องในวง LAN เดียวกันหรือไม่') 'YesNo' 'Question'
        if ($ask -ne 'Yes') { return }
        Invoke-Logged { Invoke-SshLanDiscoverable }
    })

    (Find-Scan 'BtnExport').Add_Click({
        $rows = @((Find-Scan 'HostGrid').ItemsSource)
        if (-not $rows) { Show-ScanProblem 'ยังไม่มีผลสแกน'; return }
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Filter = 'CSV (*.csv)|*.csv'
        $dlg.FileName = 'lan-devices-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.csv'
        if (-not $dlg.ShowDialog($script:ScanWin)) { return }
        $rows | Select-Object Name, Ip, Mac, Os, Services, Alias, Note, Online, Evidence | Export-Csv -LiteralPath $dlg.FileName -NoTypeInformation -Encoding UTF8
        Add-Log " [✓] บันทึกแล้ว: $($dlg.FileName)"
    })

    (Find-Scan 'BtnAudit').Add_Click({ Show-AuditWindow @((Find-Scan 'HostGrid').ItemsSource) })
    (Find-Scan 'BtnInvite').Add_Click({ Start-ScanInvite })
    (Find-Scan 'BtnStopInvite').Add_Click({ Stop-ScanInvite; Add-Log 'หยุดเชิญแล้ว ปิดลิงก์และไฟร์วอลล์แล้ว' })
    (Find-Scan 'BtnCopyInvite').Add_Click({ [Windows.Clipboard]::SetText((Find-Scan 'InviteUrl').Text); Add-Log 'คัดลอกลิงก์เชิญแล้ว' })
    (Find-Scan 'BtnInvitePkg').Add_Click({
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'เลือกโฟลเดอร์ (เช่น แฟลชไดรฟ์) สำหรับชุดติดตั้ง SSH LAN'
        if ($dlg.ShowDialog() -ne 'OK') { return }
        $dir = Join-Path $dlg.SelectedPath 'SSH LAN join'
        $ts = [bool](Find-Scan 'InviteTs').IsChecked
        $work = {
            $p = New-SshLanJoinPackage $dir '' -Tailscale:$ts
            Add-Log " [✓] ชุดติดตั้งอยู่ที่ $dir  รหัสยืนยัน $($p.ConfirmCode)"
            Add-Log '  ที่เครื่องใหม่ ดับเบิลคลิก join.cmd แล้วกลับมากดสแกน เครื่องนี้จะจับคู่กลับให้'
        }
        Invoke-Logged $work @{ dir = $dir; ts = $ts }
    })

    $script:ScanWin.Add_Closed({
        # a scan still running ends by itself in its worker and its result is remembered; nothing here waits for it
        Stop-ScanInvite
        if ($script:ScanTimer) { $script:ScanTimer.Stop() }
        $script:ScanWin = $null
    })
    $script:ScanWin.Add_Loaded({ Start-LanScan })
    $script:ScanWin.Show()
}
