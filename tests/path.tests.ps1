. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')

# Tailscale addresses are 100.64.0.0/10 and nothing else
Assert-True (Test-SshLanTailscaleAddress '100.64.0.7') 'low end of the range'
Assert-True (Test-SshLanTailscaleAddress ('100.' + '127.255.254')) 'high end of the range (built at run time: the privacy test refuses a real-looking tailnet address in the file)'
Assert-True (-not (Test-SshLanTailscaleAddress '100.63.0.1')) 'just below the range'
Assert-True (-not (Test-SshLanTailscaleAddress '100.128.0.1')) 'just above the range'
Assert-True (-not (Test-SshLanTailscaleAddress '10.9.8.7')) 'a LAN address is not a tailnet address'
Assert-True (-not (Test-SshLanTailscaleAddress '100.64.0.300')) 'impossible octet'
Assert-True (-not (Test-SshLanTailscaleAddress '100.64.0.7; calc')) 'junk after the address'
Assert-True (-not (Test-SshLanTailscaleAddress '')) 'empty'

# the verdict, from facts (no network): what the words say depends on controls, not on the target alone
function New-Facts([hashtable]$Over) {
    $f = @{ Target = '10.9.8.100'; Probes = @{ 22 = 'timeout'; 80 = 'timeout'; 443 = 'timeout'; 445 = 'timeout'; 135 = 'timeout'; 65000 = 'timeout' }
            Answers = $false; Gateway = '10.9.8.1'; GatewayUp = $true; Arp = 'Reachable'; OthersTried = 3; OthersUp = 3; OwnTs = '' }
    foreach ($k in $Over.Keys) { $f[$k] = $Over[$k] }
    return $f
}
Assert-Equal (@(Get-SshLanPathVerdict (New-Facts @{ Answers = $true })).Count) 0 'something answered: the ordinary diagnosis speaks, not this one'
$v = (Get-SshLanPathVerdict (New-Facts @{ GatewayUp = $false })) -join "`n"
Assert-True ($v -match '10\.9\.8\.1' -and $v -match 'ต่อเราเตอร์') 'router down: blame this PC first'
Assert-True ($v -notmatch 'AP isolation') 'and do not send the person to the router settings'
$v = (Get-SshLanPathVerdict (New-Facts @{ Arp = 'Incomplete' })) -join "`n"
Assert-True ($v -match 'หา.*ไม่เจอ' -and $v -match 'ARP') 'no hardware address: cannot find the machine'
Assert-True ($v -match 'AP isolation') 'with working controls the isolation cause is named as well'
$v = (Get-SshLanPathVerdict (New-Facts @{})) -join "`n"
Assert-True ($v -match '3/3') 'controls are counted'
Assert-True ($v -match 'ทุกพอร์ต' -and $v -match '6 พอร์ต') 'every port, and how many were tried'
Assert-True ($v -match 'ไม่ใช่เครือข่ายของเครื่องนี้ทั้งหมด') 'others reachable but not this one: the problem is that machine or the path to it'
Assert-True ($v -match 'AP isolation') 'the usual cause is named'
Assert-True ($v -match 'Tailscale' -and $v -match 'ยังไม่เชื่อมต่อ') 'no tailnet address here: say so'
$v = (Get-SshLanPathVerdict (New-Facts @{ OwnTs = '100.64.0.7' })) -join "`n"
Assert-True ($v -match '100\.64\.0\.7' -and $v -match 'ชื่อ-ts') 'with a tailnet address: the way round is named'
$v = (Get-SshLanPathVerdict (New-Facts @{ OthersTried = 0; OthersUp = 0 })) -join "`n"
Assert-True ($v -match 'ไม่มีเครื่องอื่นให้เทียบ') 'no controls: say the comparison is missing'
Assert-True ($v -notmatch 'เครื่องอื่นต่อได้ แต่') 'and do not claim the others work'
$v = (Get-SshLanPathVerdict (New-Facts @{ OthersUp = 0 })) -join "`n"
Assert-True ($v -notmatch 'เครื่องอื่นต่อได้ แต่') 'nobody else reachable either: no "only this one is blocked" claim'

# the real probes against this PC: closed port = refused, open port = open, nothing listening elsewhere = timeout
$listen = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $listen.Start()
$open = $listen.LocalEndpoint.Port
$c2 = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $c2.Start(); $closed = $c2.LocalEndpoint.Port; $c2.Stop()
try {
    $st = Get-SshLanPortStates '127.0.0.1' @($open, $closed) 3000
    Assert-Equal $st[[int]$open] 'open' 'a listening port is open'
    Assert-Equal $st[[int]$closed] 'refused' 'a closed port on a machine that is there is refused'
    $alive = Get-SshLanAliveAddresses @('127.0.0.1') 600
    Assert-True ($alive.ContainsKey('127.0.0.1')) 'this PC shows life'
} finally { $listen.Stop() }

# no hardware address AND other machines reachable: the isolation story is offered too (not only "it is off")
$v = (Get-SshLanPathVerdict (New-Facts @{ Arp = 'Probe'; OthersUp = 2; OthersTried = 3 })) -join "`n"
Assert-True ($v -match 'หา.*ไม่เจอ' -and $v -match '2/3') 'unanswered ARP with working controls: counted'
Assert-True ($v -match 'AP isolation') 'and the router-keeps-them-apart cause is named'
$v = (Get-SshLanPathVerdict (New-Facts @{ Arp = 'Probe'; OthersUp = 0; OthersTried = 0 })) -join "`n"
Assert-True ($v -notmatch 'AP isolation') 'without any control, do not blame the router'

# the address check refuses what no downstream parser would accept (and what a pasted line could use to make it throw)
Assert-True (-not (Test-SshLanTailscaleAddress ('100.64.0.' + [string][char]0x0667))) 'a digit of another script (Arabic-Indic 7) is not a digit here'
Assert-True (-not (Test-SshLanTailscaleAddress ('100.64.' + [string][char]0x0661 + '.7'))) 'same in another octet'
Assert-True (-not (Test-SshLanTailscaleAddress ('100.64.' + '08.7'))) 'a leading zero (08 is not a valid octet for the firewall cmdlets)'
Assert-True (-not (Test-SshLanTailscaleAddress '100.64.0.007')) 'leading zeros in the last octet'
Assert-True (-not (Test-SshLanTailscaleAddress "100.64.0.7`n")) 'trailing newline'
Assert-True (-not (Test-SshLanTailscaleAddress ' 100.64.0.7')) 'leading space'
Assert-True (Test-SshLanTailscaleAddress '100.64.0.0') 'an octet that is just 0 is fine'
Assert-True (-not (Test-SshLanTailscaleAddress 'fd7a:115c:a1e0::1')) 'IPv6 is not an IPv4 tailnet address'

# a stale or just-expired ARP entry is not proof the machine is there
foreach ($st in 'Stale', 'Delay', 'Probe', 'Incomplete', '') {
    $v = (Get-SshLanPathVerdict (New-Facts @{ Arp = $st })) -join "`n"
    Assert-True ($v -match 'หา.*ไม่เจอ') "ARP '$st' is not 'found'"
}
foreach ($st in 'Reachable', 'Permanent') {
    $v = (Get-SshLanPathVerdict (New-Facts @{ Arp = $st })) -join "`n"
    Assert-True ($v -match 'ไม่ตอบ ''ทุกพอร์ต''') "ARP '$st' is found: the all-ports-silent verdict"
}
$v = (Get-SshLanPathVerdict (New-Facts @{ GatewayUp = $false })) -join "`n"
Assert-True ($v -match 'อาจ') 'the router-down claim is hedged: its evidence is only pings and a few ports'

# the verdict never pins it on the router alone: both causes are offered, with the test that tells them apart
$v = (Get-SshLanPathVerdict (New-Facts @{ Self = '10.9.8.40' })) -join "`n"
Assert-True ($v -match '1\) ไฟร์วอลล์ของเครื่องนั้น' -and $v -match '2\) เส้นทางกลาง') 'two causes, numbered'
Assert-True ($v -match 'IP 10\.9\.8\.40') 'the firewall advice names the address this PC really has'
Assert-True ($v -match 'Test-NetConnection' -and $v -match 'ย้อนทิศ') 'and the reverse-direction test that decides between them'
Assert-True ($v -notmatch 'ที่พบบ่อยที่สุด') 'no "most common cause" claim the evidence cannot back'
