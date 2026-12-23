# the one page for connecting this PC with another (dot-sourced by app.ps1): an invite link or a USB package for a new machine, a
# password for one that already takes SSH, or swapping keys (key-ui.ps1). The map's pair button opens it with the machine filled in.
# Uses app.ps1's $window, $markup, Add-Log, Invoke-Logged
$script:ConnectWin = $null
$script:PairNode = $null

function Find-Connect([string]$Name) { $script:ConnectWin.FindName($Name) }

function Set-ConnectStatus([string]$Text, [string]$Color = '#A8B3C7') {
    if (-not $script:ConnectWin) { return }
    $s = Find-Connect 'ConnectStatus'
    $s.Text = $Text; $s.Foreground = New-Brush $Color
}

# the clipboard belongs to whichever program holds it at that moment: try a few times, then say so
function Copy-Text([string]$Text, [string]$Said) {
    for ($i = 0; ; $i++) {
        try { [Windows.Clipboard]::SetDataObject($Text, $true); break }
        catch { if ($i -ge 5) { Show-Problem 'คัดลอกไม่สำเร็จ โปรแกรมอื่นกำลังใช้คลิปบอร์ดอยู่ ลองอีกครั้ง'; return }; [Threading.Thread]::Sleep(30) }
    }
    Show-Done $Said
}

function Show-ConnectPage([string]$Page) {
    foreach ($p in 'Invite', 'Password', 'Key') {
        $on = $p -eq $Page
        (Find-Connect "Page$p").Visibility = $(if ($on) { 'Visible' } else { 'Collapsed' })
        (Find-Connect "ConTab$p").BorderBrush = New-Brush $(if ($on) { '#F5C451' } else { '#3D4E78' })
    }
    if ($Page -eq 'Password') { Show-PairChoices }
    if ($Page -eq 'Key') { Show-OwnKey }
}

# machines of the last scan that take SSH and are not paired yet, as buttons that fill the box in
function Show-PairChoices {
    $list = Find-Connect 'PairList'
    $list.Children.Clear()
    $rows = @(foreach ($d in $script:MapDevices) { if ($d.Online -and -not $d.Alias -and $d.Ports -contains 22 -and $d.Note -ne 'เครื่องนี้') { $d } })
    (Find-Connect 'PairListTitle').Visibility = $(if ($rows.Count) { 'Visible' } else { 'Collapsed' })
    foreach ($d in $rows | Select-Object -First 12) {
        $b = [Windows.Controls.Button]::new()
        $b.Content = $(if ($d.Name) { "$($d.Name) · $($d.Ip)" } else { [string]$d.Ip }); $b.Tag = [string]$d.Ip
        $b.Padding = '10,5'; $b.FontSize = 12; $b.Margin = '0,0,6,6'
        $b.Add_Click({
            param($s)
            $was = (Find-Connect 'PairBox').Text
            $user = if ($was -match "^($($script:SshLanUserRx))@") { $Matches[1] } elseif ($settings.serverUser) { $settings.serverUser } else { $env:USERNAME }
            (Find-Connect 'PairBox').Text = "$user@$($s.Tag)"
            [void](Find-Connect 'PairBox').Focus()
        })
        [void]$list.Children.Add($b)
    }
}

function Set-PairNote([string]$Text) {
    $n = Find-Connect 'PairNote'
    $n.Text = $Text; $n.Visibility = $(if ($Text) { 'Visible' } else { 'Collapsed' })
}

function Start-ConnectPair {
    $box = Find-Connect 'PairBox'
    $text = $box.Text.Trim()
    if ($text -notmatch "^($($script:SshLanUserRx))@([A-Za-z0-9][A-Za-z0-9.-]*)$") { $box.Tag = 'invalid'; Set-PairNote 'พิมพ์เป็น ผู้ใช้@IP เช่น somchai@192.0.2.20'; [void]$box.Focus(); return }
    $user = $Matches[1]; $ip = $Matches[2]
    $box.Tag = $null
    Set-PairNote ''
    # the machine is known from the map: its MAC and host key go along, so the right one is found even if its address has moved
    $n = if ($script:PairNode -and [string]$script:PairNode.Ip -eq $ip) { $script:PairNode } elseif ($script:MapModel) { @(@($script:MapModel.Nodes) + @($script:MapModel.Tailscale) | Where-Object { $_ -and $_.Ip -eq $ip })[0] }
    if ($n -and $n.IsSelf) { Set-PairNote 'นี่คือเครื่องนี้เอง เลือกเครื่องอื่น'; return }
    $both = [bool](Find-Connect 'PairBoth').IsChecked
    if ($both -and (Test-UiServer) -and -not (Test-SshLanUiAdmin)) {
        $ask = Show-AppMessage ("ให้เครื่องนั้นเข้ามาหาเครื่องนี้ด้วย ต้องใช้สิทธิ์ผู้ดูแลของ Windows`n`nใช่ = เปิดโปรแกรมใหม่แบบผู้ดูแล แล้วจับคู่อีกครั้ง`nไม่ = จับคู่ทางเดียวไปก่อน (เครื่องนี้เข้าไปหาเครื่องนั้น)") 'YesNo' 'Question'
        if ($ask -eq 'Yes') { Start-ElevatedApp; return }
        $both = $false
    }
    # said before the password is asked for, not after: without a server here only one way can work
    if ($both -and -not (Test-UiServer) -and (Show-AppMessage "เครื่องนี้ยังไม่มีตัวรับ SSH เครื่องนั้นจึงจะเข้ามาหาเครื่องนี้ไม่ได้`n`nใช่ = จับคู่ทางเดียวไปก่อน (เครื่องนี้เข้าไปหาเครื่องนั้น)`nไม่ = ยังไม่จับคู่ กลับไปกด `"ติดตั้งและเปิดรับ SSH`" ก่อน แล้วจับคู่ครั้งเดียวได้ทั้งสองทาง" 'YesNo' 'Question') -ne 'Yes') { return }
    Invoke-Logged ([scriptblock]::Create(@"
        Add-Log "กำลังจับคู่กับ `$user@`$lastIp ..."
        `$ip = `$lastIp
        if (`$mac -or `$name) {
            $($script:UiResolve)
            if (-not `$ip) { `$Out.Why = 'ยังไม่แน่ใจว่าที่อยู่นี้เป็นเครื่องที่เลือก จึงยังไม่จับคู่ (ดูเหตุผลในหน้าผลลัพธ์)'; return }
        }
        `$why = Get-SshLanNoSshReason `$ip
        if (`$why) { Add-Log "[!] `$why"; `$Out.Why = `$why; return }
        # joined from a USB package: our key already opens it and it left a hello, so no password is needed
        `$hello = Get-SshLanRemoteHello "`$user@`$ip" `$ip `$os
        if (`$hello) { [void](Complete-SshLanJoin `$hello -KeyOnly:`$keyOnly) }
        else { Invoke-SshLanPair -Target "`$user@`$ip" -Both:`$both -Mac `$mac -Name `$name }
"@)) @{
        mac = [string]$n.Mac; name = [string]$n.Name; lastIp = $ip; hostKey = [string]$n.HostKey; os = [string]$n.Os; user = $user
        both = $both; keyOnly = [bool](Find-Connect 'InviteKeyOnly').IsChecked
    } {
        param($j)
        if ($script:ConnectWin -and $j.Out.Why) { Set-PairNote "$($j.Out.Why)`n`nทางอื่น: กด `"เครื่องใหม่`" เพื่อส่งลิงก์ให้เครื่องนั้นติดตั้ง SSH เอง หรือ `"ไม่ใช้รหัสผ่าน`" ถ้าเครื่องนั้นมีโปรแกรมนี้อยู่แล้ว" }
        elseif ($script:ConnectWin -and $j.Error) { Set-PairNote $j.Error }
        elseif ($script:ConnectWin) {
            $l = @((Read-SshLanLinks).Values | Where-Object { $_.Ip -eq $j.With.lastIp } | Sort-Object { $_.At } -Descending)[0]
            $s = Get-SshLanLinkState $l
            Set-ConnectStatus $(switch ($s.State) { 'both' { 'ต่อกันได้จริงทั้งสองทางแล้ว' } 'out' { 'เครื่องนี้เข้าเครื่องนั้นได้จริงแล้ว' } 'half' { "เครื่องนี้เข้าเครื่องนั้นได้แล้ว แต่ขากลับยังไม่ได้: $($s.Why)" } default { 'เสร็จแล้ว ดูรายละเอียดในหน้าผลลัพธ์ของหน้าต่างหลัก' } }) $(if ($s.State -in 'both', 'out') { '#4ADE80' } else { '#F5C451' })
        }
        # also after an error: the way there may work while the way back does not
        if (-not $j.Out.Why) { Start-MapRefresh @(); if ($script:ConnectWin -and -not $j.Error) { Show-PairChoices } }
    } -CanStop
}

function Stop-Invite {
    if ($script:ConnectWin) {
        (Find-Connect 'InvitePanel').Visibility = 'Collapsed'
        (Find-Connect 'BtnInvite').IsEnabled = $true
    }
    if (-not $script:Invite) { return }
    # the link is dead from this moment; the firewall rule goes a moment later, in a worker
    $script:Invite.State.Stop = $true
    $script:InviteClosing = $script:Invite
    # machines that joined before the link closed are still asked about, one after the other
    $script:InviteLate = $script:Invite.Hellos
    $script:Invite = $null
    [void](Start-UiWork { Stop-SshLanInviteServer $server } @{ server = $script:InviteClosing } { param($j) if ($j.Error) { Add-Log "[!] ปิดกฎไฟร์วอลล์ของลิงก์เชิญไม่สำเร็จ: $($j.Error)" }; $script:InviteClosing = $null })
}

function Start-Invite {
    if ($script:InviteJob) { return }
    if (-not (Test-AdminOrOffer 'เปิดลิงก์เชิญเครื่อง')) { return }
    (Find-Connect 'BtnInvite').IsEnabled = $false
    Set-ConnectStatus 'กำลังเตรียมลิงก์เชิญ...'
    $script:InviteJob = Start-UiWork {
        if (-not (Get-SshLanPrimaryLanIp)) { throw 'เครื่องนี้ยังไม่ได้ต่อวง LAN จึงยังไม่มีที่อยู่ให้เครื่องอื่นเปิดลิงก์ (ใช้ชุดติดตั้ง USB แทนได้)' }
        Start-SshLanInviteServer -Tailscale:$ts
    } @{ ts = [bool](Find-Connect 'InviteTs').IsChecked } {
        param($j)
        $script:InviteJob = $null
        $inv = @($j.Result | Where-Object { $_ -and $_.Url })[0]
        if (-not $script:ConnectWin) { if ($inv) { $script:Invite = $inv; Stop-Invite }; return }
        if (-not $inv) { (Find-Connect 'BtnInvite').IsEnabled = $true; Show-Problem $(if ($j.Error) { $j.Error } else { 'เปิดลิงก์เชิญไม่สำเร็จ' }); return }
        $script:Invite = $inv
        (Find-Connect 'InviteUrl').Text = "$($inv.Url)join.cmd"
        (Find-Connect 'InviteCmd').Text = Get-SshLanInviteCommand $inv.Url
        (Find-Connect 'InviteSh').Text = "curl -fsS $($inv.Url)join.sh | sh"
        (Find-Connect 'InviteCode').Text = $inv.ConfirmCode
        (Find-Connect 'InvitePanel').Visibility = 'Visible'
        Add-Log "เริ่มเชิญแล้ว ลิงก์ใช้ได้ถึง $($inv.Expires.ToString('HH:mm')) รหัสยืนยัน $($inv.ConfirmCode) ปิดหน้าต่างนี้ = หยุดเชิญ"
        if (-not $script:InviteTimer) {
            $script:InviteTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
            $script:InviteTimer.Interval = [TimeSpan]::FromMilliseconds(500)
            $script:InviteTimer.Add_Tick({ Step-Invite })
        }
        # on a turn of its own: the window has the link and the code to draw first
        Add-UiLater { $script:InviteTimer.Start(); Step-Invite }
    }
}

function Step-Invite {
    if ($script:Invite) {
        $left = $script:Invite.Expires - (Get-Date)
        if ($left.TotalSeconds -le 0) { Stop-Invite; Add-Log 'หมดเวลาเชิญ ปิดลิงก์และไฟร์วอลล์แล้ว' }
        elseif ($script:ConnectWin) { (Find-Connect 'InviteLeft').Text = 'เหลือ {0:mm\:ss}' -f $left; $script:InviteKeyOnlyWas = [bool](Find-Connect 'InviteKeyOnly').IsChecked }
    }
    # picked in plain steps: a queue handed on by an if-expression arrives as its contents, not as the queue
    $queue = $null
    if ($script:InviteLate -and -not $script:InviteLate.IsEmpty) { $queue = $script:InviteLate } elseif ($script:Invite) { $queue = $script:Invite.Hellos }
    if ($null -eq $queue) { $script:InviteLate = $null; $script:InviteTimer.Stop(); return }
    # a pairing already running keeps the next hello in the queue for the next tick
    if ($script:Busy) { return }
    $hello = $null
    if ($queue.TryDequeue([ref]$hello)) {
        Invoke-Logged {
            Add-Log "เครื่อง $($hello.hostname) ($($hello.remote)) ติดตั้งเสร็จ กำลังจับคู่..."
            [void](Complete-SshLanJoin $hello -KeyOnly:$keyOnly)
        } @{ hello = $hello; keyOnly = [bool]$script:InviteKeyOnlyWas } { Start-MapRefresh @() }
    }
}

function New-InvitePackage {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'เลือกโฟลเดอร์ (เช่น แฟลชไดรฟ์) สำหรับชุดติดตั้ง SSH LAN'
    if ("$($dlg.ShowDialog())" -ne 'OK') { return }
    Invoke-Logged {
        Add-Log 'กำลังสร้างชุดติดตั้ง...'
        $p = New-SshLanJoinPackage $dir '' -Tailscale:$ts
        Add-Log "  ที่เครื่องใหม่ ดับเบิลคลิก join.cmd เสร็จแล้วกลับมาสแกนที่เครื่องนี้ เลือกเครื่องนั้นแล้วกดจับคู่ (ไม่ต้องใช้รหัสผ่าน)"
        Add-Log " [✓] ชุดติดตั้งอยู่ที่ $dir  รหัสยืนยัน $($p.ConfirmCode)"
    } @{ dir = (Join-Path $dlg.SelectedPath 'SSH LAN join'); ts = [bool](Find-Connect 'InviteTs').IsChecked } {
        param($j)
        if (-not $j.Error) { try { Start-Process explorer.exe "`"$($j.With.dir)`"" } catch { } }
    }
}

# $Page = 'invite', 'password' or 'key'. $Node = the machine chosen on the map, $User = the name to log in with there.
# Built in turns of its own (load, buttons, page, show), so the main window never stands still for the whole of it
function Show-ConnectWindow([string]$Page = 'invite', $Node = $null, [string]$User = '') {
    $script:ConnectAsk = @{ Page = $Page; Node = $Node; User = $User }
    if ($script:ConnectWin) {
        # pressed again while it is still opening: the last ask wins
        if (-not $script:ConnectWin.IsLoaded) { return }
        if ("$($script:ConnectWin.WindowState)" -eq 'Minimized') { $script:ConnectWin.WindowState = 'Normal' }
        Enter-ConnectPage; Enter-ConnectWindow
        return
    }
    $res = [regex]::Match($markup, '(?s)<Window\.Resources>.*?</Window\.Resources>').Value
    $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan-connect.xaml'), [Text.Encoding]::UTF8).Replace('<!--RESOURCES-->', $res)
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($text))
    try { $script:ConnectWin = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Dispose() }
    if ($window.IsLoaded) { $script:ConnectWin.Owner = $window }
    if ($window.Icon) { $script:ConnectWin.Icon = $window.Icon }
    $script:ConnectWin.MaxHeight = [Math]::Min(820, [Windows.SystemParameters]::WorkArea.Height - 20)
    $script:PairNode = $null; $script:KeyOwn = ''; $script:KeyBundle = ''; $script:KeyAutoTarget = ''; $script:KeyAsked = $false
    Add-UiLater { Initialize-ConnectButtons }
    Add-UiLater { Enter-ConnectPage }
    Add-UiLater { $script:ConnectWin.Show(); Enter-ConnectWindow }
}

function Initialize-ConnectButtons {
    foreach ($p in 'Invite', 'Password', 'Key') { (Find-Connect "ConTab$p").Tag = $p; (Find-Connect "ConTab$p").Add_Click({ param($s) Show-ConnectPage $s.Tag }) }
    (Find-Connect 'BtnInvite').Add_Click({ Start-Invite })
    (Find-Connect 'BtnStopInvite').Add_Click({ Stop-Invite; Add-Log 'หยุดเชิญแล้ว ปิดลิงก์และไฟร์วอลล์แล้ว' })
    (Find-Connect 'BtnCopyInvite').Add_Click({ Copy-Text (Find-Connect 'InviteUrl').Text 'คัดลอกลิงก์เชิญแล้ว วางส่งให้เครื่องนั้นได้เลย' })
    (Find-Connect 'BtnCopyCmd').Add_Click({ Copy-Text (Find-Connect 'InviteCmd').Text 'คัดลอกคำสั่งแล้ว ที่เครื่องนั้นกด Win + R แล้ววาง' })
    (Find-Connect 'BtnCopySh').Add_Click({ Copy-Text (Find-Connect 'InviteSh').Text 'คัดลอกคำสั่งแล้ว วางใน Terminal ของเครื่องนั้น' })
    (Find-Connect 'BtnInvitePkg').Add_Click({ New-InvitePackage })
    (Find-Connect 'BtnPair').Add_Click({ Start-ConnectPair })
    (Find-Connect 'PairBox').Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'Return') { $e.Handled = $true; Start-ConnectPair } })
    (Find-Connect 'BtnClose').Add_Click({ $script:ConnectWin.Close() })
    Initialize-KeyPage
    $script:ConnectWin.Add_Closed({ Stop-Invite; $script:ConnectWin = $null; [void]$window.Activate() })
}

function Enter-ConnectPage {
    $ask = $script:ConnectAsk
    if ($ask.Node) {
        $script:PairNode = $ask.Node
        (Find-Connect 'PairBox').Text = "$($ask.User)@$($ask.Node.Ip)"
        Set-PairNote ''
    }
    Show-ConnectPage $ask.Page
}

function Enter-ConnectWindow {
    [void]$script:ConnectWin.Activate()
    if ($script:ConnectAsk.Page -eq 'password') { [void](Find-Connect 'PairBox').Focus() }
}
