# what can be done with one machine: the buttons of the map's side panel (dot-sourced by app.ps1). The machine is the one chosen on
# the map or in the table; its address is looked up again before anything is opened or sent. Uses app.ps1's Invoke-Logged, Show-Problem

function Get-DeviceChosen {
    $n = if ($script:MapModel -and $script:MapSelected) { Get-MapNode $script:MapSelected }
    if (-not $n) { Show-Problem 'เลือกเครื่องในแผนผังหรือรายการก่อน' }
    return $n
}

# the user name for the chosen machine; '' and the reason on screen when there is none to use
function Get-DeviceUser {
    $box = Find-Map 'SideUser'
    $user = $box.Text.Trim()
    if (Test-SshLanUserName $user) { return $user }
    Show-Problem 'ใส่ชื่อผู้ใช้ของเครื่องนั้นก่อน (ช่อง "ผู้ใช้บนเครื่องนั้น") เช่น somchai หรือ โดเมน\ชื่อ สำหรับบัญชีของบริษัท'
    [void]$box.Focus()
    return ''
}

# a paired machine is a name ssh resolves itself (the app keeps it pointed at its machine), otherwise user@address
function Get-DeviceTarget($Node) {
    if ($Node.Alias) { return [string]$Node.Alias }
    $user = Get-DeviceUser
    if ($user) { return "$user@$($Node.Ip)" }
}

# which buttons make sense for this machine; the ones that do not say why when pointed at
function Update-DeviceActions($Node) {
    $set = { param($Name, $On, $Tip) $b = Find-Map $Name; $b.IsEnabled = [bool]$On; if ($Tip) { $b.ToolTip = $Tip } }
    & $set 'BtnSidePair' (-not $Node.IsSelf) $(if ($Node.IsSelf) { 'นี่คือเครื่องนี้เอง' } else { 'ใส่กุญแจของเครื่องนี้ลงเครื่องนั้น ใช้รหัสผ่านครั้งเดียว ครั้งต่อไปเข้าได้เลย' })
    & $set 'BtnSideDiagnose' (-not $Node.IsSelf) $(if ($Node.IsSelf) { 'นี่คือเครื่องนี้เอง ใช้ปุ่ม "ทดสอบการเชื่อมต่อ" ที่หน้าหลัก' } elseif ($Node.Paired) { 'ลองเข้าจริงทั้งขาไปและขากลับ ซ่อมสิ่งที่ซ่อมจากเครื่องนี้ได้ แล้วบอกสิ่งที่เหลือ' } else { 'ไล่ดูทีละชั้นว่าติดตรงไหน ก่อนจับคู่' })
    & $set 'BtnWake' ($Node.Mac -and -not $Node.IsSelf) $(if (-not $Node.Mac) { 'ไม่รู้ MAC ของเครื่องนี้ (สแกนตอนเครื่องเปิดอยู่หนึ่งครั้งก่อน)' } else { 'ส่งสัญญาณ Wake-on-LAN ไปที่ MAC ของเครื่องนี้' })
    foreach ($b in 'BtnRestart', 'BtnShutdown', 'BtnRun', 'CmdBox') { (Find-Map $b).IsEnabled = -not $Node.IsSelf }
}

# the map and the table are a cache: this block (worker side) asks where the machine is right now (ARP by MAC, DNS/mDNS by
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
        if (`$why) { Add-Log "[!] `$why"; Add-Log 'กด "ตรวจและซ่อม" ในหน้าของเครื่องนี้ เพื่อดูว่าติดตรงไหน'; return }
        if (-not (Test-SshLanTargetText `$target)) { throw 'ชื่อผู้ใช้ไม่ถูกต้อง' }
        `$ssh = Join-Path `$env:SystemRoot 'System32\OpenSSH\ssh.exe'
        Start-Process -FilePath (Join-Path `$env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList '-NoExit', '-NoProfile', '-EncodedCommand', (ConvertTo-SshLanEncodedCommand "& '`$ssh' '`$target'")
        Add-Log " [✓] เปิดหน้าต่าง SSH ไปที่ `$target แล้ว"
"@)) @{ alias = [string]$Row.Alias; mac = [string]$Row.Mac; name = [string]$Row.Name; lastIp = [string]$Row.Ip; hostKey = [string]$Row.HostKey; user = $User } -CanStop
}

# check and repair: both ways are really tried, what can be put right from here is, the rest is said in words (link.ps1).
# A machine that is not paired gets the walk along the path instead: what is missing before a pairing can work
function Start-LinkRepair($Row, [string]$User) {
    Invoke-Logged ([scriptblock]::Create(@"
        Add-Log "ตรวจการเชื่อมต่อกับ `$(if (`$name) { `$name } else { `$lastIp })..."
        $($script:UiResolve)
        if (-not `$ip) { `$ip = `$lastIp }
        Repair-SshLanLink -Alias `$alias -Ip `$ip -User `$user -Os `$os -Mac `$mac -HostKey `$hostKey -Name `$name -Ask { param(`$Text) Show-SshLanQuestion `$Text }
        `$Out.NeedAdmin = [bool]`$global:SshLanNeedAdmin
"@)) @{ alias = [string]$Row.Alias; mac = [string]$Row.Mac; name = [string]$Row.Name; lastIp = [string]$Row.Ip; hostKey = [string]$Row.HostKey; os = [string]$Row.Os; user = $User } {
        param($j)
        Update-MapModel
        if ($j.Out.NeedAdmin) { [void](Test-AdminOrOffer 'ซ่อมให้เครื่องนั้นเข้าเครื่องนี้ได้') }
    } -CanStop
}

# after every scan: do the paired machines really connect? In a worker of its own, so the map is there at once and each answer
# is put on it as it comes in
function Start-LinkCheck {
    if ($script:LinkJob -or -not @($script:MapDevices | Where-Object { $_.Alias -and $_.Online }).Count) { return }
    $script:LinkJob = Start-UiWork { Update-SshLanLinks $devices { param($Alias) Send-Ui 'link' $Alias } } @{ devices = @($script:MapDevices) } { $script:LinkJob = $null } { if ($script:MapWin) { Update-MapModel } }
}

function Open-DeviceSsh {
    $n = Get-DeviceChosen
    if (-not $n) { return }
    $user = if ($n.Alias) { '' } else { Get-DeviceUser }
    if (-not $n.Alias -and -not $user) { return }
    Start-SshSession (ConvertTo-MapRow $n) $user
}

# Remote Desktop, web page, shared folders: opened only when something answers there, otherwise the reason is said
$script:DeviceThing = @{
    rdp = @{ Ports = @(3389); What = 'Remote Desktop'; Fix = 'เปิดที่เครื่องนั้น: การตั้งค่า > ระบบ > เดสก์ท็อประยะไกล (Windows รุ่น Home ไม่มี)' }
    web = @{ Ports = @(80, 443, 8080); What = 'หน้าเว็บ'; Fix = 'เครื่องนี้อาจไม่มีหน้าเว็บ หรือใช้พอร์ตอื่น' }
    share = @{ Ports = @(445); What = 'ไฟล์แชร์'; Fix = 'เปิดที่เครื่องนั้น: เปิดการแชร์ไฟล์ และตั้งเครือข่ายเป็นส่วนตัว (Private)' }
}
function Open-DeviceThing([string]$Kind) {
    $n = Get-DeviceChosen
    if (-not $n) { return }
    $thing = $script:DeviceThing[$Kind]
    Invoke-Logged ([scriptblock]::Create(@"
        Add-Log "กำลังเปิด`$what ของ `$(if (`$name) { `$name } else { `$lastIp })..."
        $($script:UiResolve)
        if (-not `$ip) { return }
        foreach (`$p in `$ports) { if ((Get-SshLanPortState `$ip `$p 1500) -eq 'open') { `$Out.Ip = `$ip; `$Out.Port = `$p; return } }
        Add-Log "[!] `$ip ไม่ตอบที่พอร์ต `$(`$ports -join ', ') จึงยังเปิด`$what ไม่ได้ `$fix"
"@)) @{ what = $thing.What; fix = $thing.Fix; ports = $thing.Ports; mac = [string]$n.Mac; name = [string]$n.Label; lastIp = [string]$n.Ip; hostKey = [string]$n.HostKey; kind = $Kind } {
        param($j)
        if (-not $j.Out.Port) { return }
        $ip = $j.Out.Ip; $port = [int]$j.Out.Port
        try {
            switch ($j.With.kind) {
                'rdp' { Start-Process mstsc.exe "/v:$ip" }
                'share' { Start-Process explorer.exe "\\$ip" }
                'web' { Start-Process $(if ($port -eq 443) { "https://$ip" } elseif ($port -eq 80) { "http://$ip" } else { "http://${ip}:$port" }) }
            }
            Add-Log " [✓] เปิด$($j.With.what)ของ $ip แล้ว"
        } catch { Add-Log "[!] เปิด$($j.With.what)ไม่ได้: $($_.Exception.Message)" }
    } -Stay
}

function Start-DeviceWake {
    $n = Get-DeviceChosen
    if (-not $n) { return }
    if (-not $n.Mac) { Show-Problem 'ไม่รู้ MAC ของเครื่องนี้ (สแกนตอนเครื่องเปิดอยู่หนึ่งครั้งก่อน)'; return }
    Invoke-Logged { Send-SshLanWakeOnLan $wakeMac } @{ wakeMac = [string]$n.Mac } -Stay
}

function Start-DeviceCommand {
    $n = Get-DeviceChosen
    if (-not $n) { return }
    $cmd = (Find-Map 'CmdBox').Text.Trim()
    if (-not $cmd) { Show-Problem 'พิมพ์คำสั่งที่จะรันก่อน เช่น hostname'; [void](Find-Map 'CmdBox').Focus(); return }
    $target = Get-DeviceTarget $n
    if (-not $target) { return }
    Invoke-Logged {
        Add-Log "รันบน ${who}: $cmd"
        Invoke-SshLanRemote $who $cmd
    } @{ who = $target; cmd = $cmd } -CanStop
}

function Start-DevicePower([bool]$Restart) {
    $n = Get-DeviceChosen
    if (-not $n) { return }
    $target = Get-DeviceTarget $n
    if (-not $target) { return }
    $what = if ($Restart) { 'รีสตาร์ท' } else { 'ปิด' }
    if ((Show-AppMessage "${what}เครื่อง $($n.Label) ($($n.Ip)) หรือไม่`n`nงานที่เปิดค้างไว้บนเครื่องนั้นอาจหาย" 'YesNo' 'Warning') -ne 'Yes') { return }
    Invoke-Logged { Add-Log "กำลังสั่ง${what}เครื่อง $who ..."; if (-not $os) { $os = Get-SshLanOsGuess (Get-SshLanSshBanner $ip) @(22) }; Invoke-SshLanPower $who $os -Restart:$restart } @{ what = $what; who = $target; os = [string]$n.Os; ip = [string]$n.Ip; restart = $Restart }
}

function Export-DeviceCsv {
    $rows = @($script:MapDevices)
    if (-not $rows.Count) { Show-Problem 'ยังไม่มีผลสแกน'; return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = 'บันทึกรายการเครื่องเป็น CSV (มี IP และ MAC จริง)'
    $dlg.Filter = 'CSV (*.csv)|*.csv'
    $dlg.FileName = 'lan-devices-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.csv'
    if ($dlg.ShowDialog($window) -ne $true) { return }
    try {
        $rows | Select-Object Name, Ip, Mac, Os, Services, Alias, Note, Online, Evidence | Export-Csv -LiteralPath $dlg.FileName -NoTypeInformation -Encoding UTF8
        Show-Done "บันทึกแล้ว: $($dlg.FileName)"
    } catch { Show-Problem "บันทึกไม่สำเร็จ: $($_.Exception.Message)" }
}

function Initialize-DeviceActions {
    (Find-Map 'BtnSideSsh').Add_Click({ Open-DeviceSsh })
    (Find-Map 'BtnSidePair').Add_Click({ $n = Get-DeviceChosen; if ($n) { $u = Get-DeviceUser; if ($u) { Show-ConnectWindow 'password' $n $u } } })
    (Find-Map 'BtnSideDiagnose').Add_Click({ $n = Get-DeviceChosen; if ($n) { $u = Get-DeviceUser; if ($u) { Start-LinkRepair (ConvertTo-MapRow $n) $u } } })
    (Find-Map 'BtnRdp').Add_Click({ Open-DeviceThing 'rdp' })
    (Find-Map 'BtnWeb').Add_Click({ Open-DeviceThing 'web' })
    (Find-Map 'BtnShare').Add_Click({ Open-DeviceThing 'share' })
    (Find-Map 'BtnWake').Add_Click({ Start-DeviceWake })
    (Find-Map 'BtnRun').Add_Click({ Start-DeviceCommand })
    (Find-Map 'CmdBox').Add_PreviewKeyDown({ param($s, $e) if ("$($e.Key)" -eq 'Return') { $e.Handled = $true; Start-DeviceCommand } })
    (Find-Map 'BtnRestart').Add_Click({ Start-DevicePower $true })
    (Find-Map 'BtnShutdown').Add_Click({ Start-DevicePower $false })
}
