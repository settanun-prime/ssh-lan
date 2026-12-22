# --- "why can't these two machines reach each other": evidence about the PATH, not just the target ---
# dot-sourced by ssh-lan.ps1 after its own functions
#
# A machine that answers nothing on any port while both machines' firewalls are right is not a firewall problem: the
# packets are dropped on the way (a router that keeps Wi-Fi apart from the wired network, a guest network, a mesh node)
# or the machine is off. This tells the two apart from this PC's side, using controls: the router, the other devices on
# the same network, the hardware (ARP) address of the target.

# an address from the Tailscale range (100.64.0.0/10)
function Test-SshLanTailscaleAddress([string]$Ip) {
    # [0-9], never \d: in .NET \d also matches digits of other scripts, which no parser downstream accepts. No leading
    # zeros (08 is not a valid octal octet and the firewall cmdlets refuse it), no trailing newline, and the address
    # must survive a round trip through the real parser unchanged.
    if ("$Ip" -notmatch '^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$') { return $false }
    $a = $null
    if (-not [Net.IPAddress]::TryParse($Ip, [ref]$a)) { return $false }
    return ($a.ToString() -ceq $Ip)
}

# this PC's own Tailscale address, '' when Tailscale is not installed or not connected
function Get-SshLanOwnTailscaleIp {
    try {
        $ts = Get-SshLanTailscaleExe
        if (-not $ts) { return '' }
        foreach ($l in @(Invoke-SshLanNative $ts @('ip', '-4') 4000)) {
            $s = "$l".Trim()
            if (Test-SshLanTailscaleAddress $s) { return $s }
        }
    } catch { }
    return ''
}

# which of these ports answer, and how: 'open' / 'refused' (the machine is there and said no) / 'timeout' (silence)
function Get-SshLanPortStates([string]$Ip, [int[]]$Ports, [int]$Ms = 2500) {   # Windows retries a connect after a reset, so a refusal can take ~1 s to show
    $jobs = foreach ($p in $Ports) {
        $c = New-Object System.Net.Sockets.TcpClient
        [pscustomobject]@{ Port = $p; Client = $c; Task = $c.ConnectAsync($Ip, $p) }
    }
    Start-Sleep -Milliseconds $Ms
    $out = @{}
    foreach ($j in @($jobs)) {
        $state = 'timeout'
        if ($j.Task.IsCompleted) {
            if (-not $j.Task.IsFaulted -and $j.Client.Connected) { $state = 'open' }
            else {
                $se = $j.Task.Exception.InnerException -as [System.Net.Sockets.SocketException]
                if ($se -and $se.SocketErrorCode -eq 'ConnectionRefused') { $state = 'refused' }
            }
        }
        $out[[int]$j.Port] = $state
        $j.Client.Close()
    }
    return $out
}

# which of these addresses show any sign of life (ping, or any common port open or refused)
function Get-SshLanAliveAddresses([string[]]$Ips, [int]$Ms = 900) {
    # $Ms is the ping timeout. The TCP connects get at least 2.5 s: Windows retries a connect after a reset, so a machine
    # that answers "refused" only shows up after ~2.1 s (measured) and would otherwise count as dead.
    $tcpWait = [Math]::Max($Ms + 100, 2500)
    $jobs = New-Object System.Collections.Generic.List[object]
    foreach ($ip in $Ips) {
        $pg = New-Object System.Net.NetworkInformation.Ping
        $jobs.Add([pscustomobject]@{ Ip = $ip; Kind = 'ping'; Obj = $pg; Task = $pg.SendPingAsync($ip, $Ms) })
        foreach ($p in 22, 80, 443, 445) {
            $c = New-Object System.Net.Sockets.TcpClient
            $jobs.Add([pscustomobject]@{ Ip = $ip; Kind = 'tcp'; Obj = $c; Task = $c.ConnectAsync($ip, $p) })
        }
    }
    Start-Sleep -Milliseconds $tcpWait
    $alive = @{}
    foreach ($j in $jobs) {
        if ($j.Task.IsCompleted) {
            if ($j.Kind -eq 'ping') { if (-not $j.Task.IsFaulted -and "$($j.Task.Result.Status)" -eq 'Success') { $alive[$j.Ip] = $true } }
            elseif (-not $j.Task.IsFaulted -and $j.Obj.Connected) { $alive[$j.Ip] = $true }
            else {
                $se = $j.Task.Exception.InnerException -as [System.Net.Sockets.SocketException]
                if ($se -and $se.SocketErrorCode -eq 'ConnectionRefused') { $alive[$j.Ip] = $true }
            }
        }
        if ($j.Kind -eq 'ping') { $j.Obj.Dispose() } else { $j.Obj.Close() }
    }
    return $alive
}

# everything the verdict needs, measured now
function Get-SshLanPathFacts([string]$Ip) {
    # the router this PC really uses: the default route with the lowest metric
    $gw = [string](@(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric } |
            ForEach-Object { $_.NextHop } | Where-Object { $_ -and $_ -ne '0.0.0.0' })[0])
    $self = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress
    # controls: devices seen recently on this network, other than this PC, the router and the target
    $cand = @()
    try {
        $knownPath = Get-SshLanKnownDevicesPath
        if (Test-Path -LiteralPath $knownPath) {
            $cand = @(ConvertFrom-SshLanJsonList (Get-Content -LiteralPath $knownPath -Raw -Encoding UTF8) |
                Where-Object { $_.Ip -and (Test-SshLanRecentlySeen ([string]$_.LastSeen)) -and [string]$_.Ip -notin @($Ip, $gw) -and @($self) -notcontains [string]$_.Ip } |
                ForEach-Object { [string]$_.Ip } | Select-Object -First 4)
        }
    } catch { $cand = @() }
    # ...plus whoever this PC's ARP table has lately seen on the same /24 (the app's own scan list can be days old)
    try {
        $prefix = (($Ip -split '\.')[0..2] -join '.') + '.'
        $seen = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
                "$($_.State)" -in 'Reachable', 'Stale', 'Delay', 'Permanent' -and "$($_.IPAddress)".StartsWith($prefix) -and
                "$($_.IPAddress)" -notmatch '\.(0|255)$' -and "$($_.LinkLayerAddress)" -match '^[0-9A-Fa-f]{2}(-[0-9A-Fa-f]{2}){5}$' -and
                "$($_.LinkLayerAddress)" -notmatch '^(FF-FF|01-00-5E)' } | ForEach-Object { [string]$_.IPAddress })
        $cand = @(@($seen) + @($cand) | Where-Object { $_ -and $_ -ne $Ip -and $_ -ne $gw -and @($self) -notcontains $_ } | Select-Object -Unique | Select-Object -First 4)
    } catch { }
    # ranges marked safe (production lines): their machines are not used for comparing, and the one asked about is only asked for SSH
    $cand = @(if ($cand) { Select-SshLanMayKnock $cand })
    $probe = Get-SshLanPortStates $Ip $(if (@(Select-SshLanMayKnock @($Ip)).Count) { @(22, 80, 443, 445, 135, 65000) } else { @(22) })
    # the router and the controls are checked in one go (one wait, not one per address)
    $alive = Get-SshLanAliveAddresses @(@(if ($gw) { Select-SshLanMayKnock @($gw) }) + @($cand) | Where-Object { $_ })
    # a router that drops ping and has none of the probed ports open still shows in the ARP table when it is there
    $gwUp = $false
    if ($gw) {
        $gwArp = ''
        try { $gwArp = "$((Get-NetNeighbor -IPAddress $gw -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).State)" } catch { }
        $gwUp = [bool]($alive.ContainsKey($gw) -or $gwArp -in 'Reachable', 'Permanent')
    }
    $arp = ''
    try { $arp = "$((Get-NetNeighbor -IPAddress $Ip -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).State)" } catch { }
    return @{
        Target = $Ip; Self = (Get-SshLanPrimaryLanIp); Probes = $probe
        Answers = [bool](@($probe.Values | Where-Object { $_ -in 'open', 'refused' }).Count)
        Gateway = $gw; GatewayUp = $gwUp; Arp = $arp
        OthersTried = $cand.Count; OthersUp = @($alive.Keys | Where-Object { $_ -ne $gw }).Count
        OwnTs = (Get-SshLanOwnTailscaleIp)
    }
}

# the words, from the facts (pure: tested without a network). Empty when the target answered at all: then the normal
# diagnosis (refused / open / login) explains it.
function Get-SshLanPathVerdict($F) {
    if ($F.Answers) { return @() }
    $L = New-Object System.Collections.Generic.List[string]
    $ports = @($F.Probes.Keys).Count
    if ($F.Gateway -and -not $F.GatewayUp) {
        $L.Add("[!] เครื่องนี้อาจต่อเราเตอร์ ($($F.Gateway)) ไม่ได้ (ไม่มีคำตอบจากเราเตอร์เลย) ตรวจ Wi-Fi/สายแลนของเครื่องนี้ก่อน ปลายทางอาจไม่ใช่ต้นเหตุ")
        return @($L)
    }
    # only a fresh answer counts as "found": a Stale or Delay entry is what a machine that was just switched off still has
    $found = "$($F.Arp)" -in 'Reachable', 'Permanent'
    if (-not $found) {
        $L.Add("[!] หาเครื่อง $($F.Target) ในวงไม่เจอเลย (ไม่ตอบแม้การถามหาที่อยู่ฮาร์ดแวร์ ARP)")
        $L.Add('    เป็นไปได้: เครื่องปิด/หลับ, ไม่ได้อยู่วง LAN เดียวกัน, หรือ IP เปลี่ยนไปแล้ว (ดูเลขใหม่ที่เครื่องนั้น หรือใช้ชื่อที่แอปจำไว้)')
        if ($F.OthersTried -gt 0 -and $F.OthersUp -gt 0) {
            $L.Add("    เครื่องอื่นในวงต่อได้ ($($F.OthersUp)/$($F.OthersTried)) แต่เครื่องนี้ไม่ได้: ถ้าเครื่องนั้นเปิดอยู่ ให้สงสัยว่าเราเตอร์แยกสองฝั่งออกจากกัน (Wi-Fi กับสายแลน, AP isolation, Guest network, mesh) ซึ่งกั้นแม้การถามหา ARP")
            $L.Add('    ทดสอบแบบแยกสาเหตุ: ให้ทั้งสองเครื่องอยู่สื่อเดียวกัน (ทั้งคู่ Wi-Fi หรือทั้งคู่สายแลน) แล้วลองใหม่')
        }
        if ($F.OwnTs) { $L.Add("    ทางเลี่ยงที่ไม่ผ่านเราเตอร์: Tailscale (เครื่องนี้คือ $($F.OwnTs)) ใช้ ssh ชื่อ-ts ถ้าเครื่องนั้นมี Tailscale และแลกกุญแจไว้แล้ว") }
        else { $L.Add('    ทางเลี่ยงที่ไม่ผ่านเราเตอร์: Tailscale (ตอนนี้ Tailscale บนเครื่องนี้ยังไม่เชื่อมต่อ)') }
        return @($L)
    }
    $ctl = if ($F.OthersTried -gt 0) { "ต่อเราเตอร์ได้ และต่อเครื่องอื่นในวงได้ $($F.OthersUp)/$($F.OthersTried) เครื่อง" } else { 'ต่อเราเตอร์ได้ (ไม่มีเครื่องอื่นให้เทียบ)' }
    $L.Add("[!] สรุป: เครื่องนี้$ctl แต่เครื่อง $($F.Target) ไม่ตอบ 'ทุกพอร์ต' ($ports พอร์ตที่ลอง) ทั้งที่หาที่อยู่ฮาร์ดแวร์ของมันเจอ")
    $L.Add('    แปลว่าแพ็กเก็ตถูกทิ้ง ที่เครื่องนั้นหรือระหว่างทาง ไม่ใช่เรื่องกุญแจหรือรหัสผ่าน ยังบอกไม่ได้ว่าข้อไหน มี 2 ทางที่เป็นไปได้:')
    if ($F.OthersTried -gt 0 -and $F.OthersUp -gt 0) {
        $L.Add('    (เครื่องอื่นต่อได้ ปัญหาจึงอยู่ที่เครื่องนั้นหรือเส้นทางไปหาเครื่องนั้นโดยเฉพาะ ไม่ใช่เครือข่ายของเครื่องนี้ทั้งหมด)')
    }
    $me = if ($F.Self) { " $($F.Self)" } else { 'ของเครื่องนี้' }
    $L.Add("    1) ไฟร์วอลล์ของเครื่องนั้น: ตรวจว่ากฎ SSH อนุญาต IP$me จริง และกฎมีผลแล้ว (กด 'เปิดรับ SSH' บนเครื่องนั้นอีกครั้ง) หรือเปิดบันทึกแพ็กเก็ตที่ถูกทิ้ง: Set-NetFirewallProfile -Profile Any -LogBlocked True แล้วดู DROP ใน pfirewall.log")
    $L.Add('    2) เส้นทางกลาง: ถ้าเครื่องหนึ่งต่อ Wi-Fi อีกเครื่องต่อสายแลน เราเตอร์/ตัวขยายสัญญาณอาจแยกสองฝั่ง (AP isolation, Guest network, mesh)')
    $L.Add('    ตัดสินด้วยการลองย้อนทิศ: ที่เครื่องนั้นรัน Test-NetConnection <IP เครื่องนี้> -Port 22 ถ้าติด = เครือข่ายไม่ได้กั้น ปัญหาอยู่ที่ขาเข้าของเครื่องนั้น (ข้อ 1) ถ้าไม่ติดเหมือนกัน = ดูข้อ 2 และลองให้ทั้งสองเครื่องอยู่สื่อเดียวกัน')
    if ($F.OwnTs) {
        $L.Add("    ทางเลี่ยงที่ไม่ผ่านเราเตอร์: Tailscale (เครื่องนี้คือ $($F.OwnTs)) ถ้าเครื่องนั้นมี Tailscale ด้วย แลกกุญแจใหม่ผ่าน 'เพิ่มกุญแจเครื่องอื่น' แล้วใช้ ssh ชื่อ-ts")
    } else {
        $L.Add('    ทางเลี่ยงที่ไม่ผ่านเราเตอร์: Tailscale แต่ Tailscale บนเครื่องนี้ยังไม่เชื่อมต่อ (เปิดแอป Tailscale ให้ขึ้นสถานะเชื่อมต่อก่อน)')
    }
    return @($L)
}

function Write-SshLanPathVerdict([string]$Ip) {
    foreach ($line in @(Get-SshLanPathVerdict (Get-SshLanPathFacts $Ip))) { Write-Host " $line" }
}
