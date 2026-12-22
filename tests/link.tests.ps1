. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')

# does a paired machine really connect: reading ssh's answer, the way back, and what is shown
$box = Join-Path $env:TEMP "sshlan-link-$(Get-Random)"
New-Item -ItemType Directory -Force -Path (Join-Path $box '.ssh') | Out-Null
$was = $env:USERPROFILE; $wasData = $env:SSH_LAN_DATA_DIR
$env:USERPROFILE = $box; $env:SSH_LAN_DATA_DIR = Join-Path $box 'data'
try {
    # --- ssh's own words -> why ---
    foreach ($c in @(
        @(0, '', ''), @(1, 'whatever the machine said', ''),
        @(255, 'amy@192.0.2.20: Permission denied (publickey).', 'key'),
        @(255, 'Received disconnect from 192.0.2.20 port 22:2: Too many authentication failures', 'key'),
        @(255, "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @`nHost key verification failed.", 'hostkey'),
        @(255, 'ssh: connect to host 192.0.2.20 port 22: Connection refused', 'refused'),
        @(255, 'ssh: connect to host 192.0.2.20 port 22: Connection timed out', 'timeout'),
        @(255, 'ssh: Could not resolve hostname box: No such host is known.', 'name'),
        @(255, 'ssh: connect to host 192.0.2.20 port 22: No route to host', 'route'),
        @(255, 'kex_exchange_identification: read: Connection reset', 'closed'),
        @(255, 'Bad owner or permissions on C:\\Users\\amy/.ssh/config', 'files'),
        @(-1, '', 'timeout'), @(255, 'something new', 'other'))) {
        Assert-Equal (Get-SshLanLinkFault $c[0] $c[1]) $c[2] "exit $($c[0]) '$($c[1])'"
    }
    foreach ($way in 'out', 'in') { foreach ($f in 'key', 'hostkey', 'refused', 'timeout', 'route', 'name', 'closed', 'files', 'other') { $w = Get-SshLanLinkWhy $way $f; Assert-True ($w.Why -and $w.Fix) "$way $f has a reason and a way out of it" } }
    Assert-Equal (Get-SshLanLinkSaid @('Warning: Permanently added x', 'amy@x: Permission denied (publickey).', '')) 'amy@x: Permission denied (publickey).' 'the line that says it'

    # --- a name alone is never "connected" ---
    Assert-Equal (Get-SshLanLinkState $null).State 'unknown' 'never tried'
    Assert-Equal (Get-SshLanLinkState @{ Out = 'ok'; In = 'ok' }).State 'both' 'both ways'
    Assert-Equal (Get-SshLanLinkState @{ Out = 'ok'; In = 'none' }).State 'out' 'the way back was never set up: not a fault'
    $half = Get-SshLanLinkState @{ Out = 'ok'; In = 'timeout' }
    Assert-Equal $half.State 'half' 'one way only'; Assert-True ($half.Why -match 'ไฟร์วอลล์ของเครื่องนี้') 'and says it is the firewall here'
    Assert-Equal (Get-SshLanLinkState @{ Out = 'key'; In = '' }).State 'fail' 'does not get in'

    # --- kept, and asked again in time ---
    Save-SshLanLink 'box' @{ Ip = '192.0.2.20'; Out = 'ok'; In = 'ok'; Name = 'me' }
    Save-SshLanLink 'nas' @{ Ip = '192.0.2.21'; Out = 'key'; In = ''; Said = 'denied' }
    $l = Read-SshLanLinks
    Assert-Equal $l.Count 2 'both are kept'; Assert-Equal $l['nas'].Out 'key' 'the fault is read back'; Assert-Equal $l['nas'].Said 'denied' 'and what ssh said'
    Assert-True (Test-SshLanLinkFresh $l['box'] '192.0.2.20' (Get-Date).AddMinutes(9)) 'a good answer holds for ten minutes'
    Assert-True (-not (Test-SshLanLinkFresh $l['box'] '192.0.2.20' (Get-Date).AddMinutes(11))) 'then it is asked again'
    Assert-True (-not (Test-SshLanLinkFresh $l['nas'] '192.0.2.21' (Get-Date).AddMinutes(3))) 'a fault is asked again sooner'
    Assert-True (-not (Test-SshLanLinkFresh $l['box'] '192.0.2.99')) 'another address: the answer was about the old one'

    # --- what the other machine answers ---
    $b = ConvertFrom-SshLanBackAnswer @('banner', 'SSHLAN name=me ip=192.0.2.5 rc=0', '')
    Assert-True ($b.Ok -and $b.Name -eq 'me' -and $b.Ip -eq '192.0.2.5') 'it got in here'
    Assert-Equal (ConvertFrom-SshLanBackAnswer @('SSHLAN name= ip=192.0.2.5 rc=-2')).Fault 'none' 'it has no name for this PC'
    Assert-Equal (ConvertFrom-SshLanBackAnswer @('SSHLAN name=me ip=192.0.2.5 rc=255', 'me@192.0.2.5: Permission denied (publickey).')).Fault 'key' 'it was turned away'
    Assert-True ($null -eq (ConvertFrom-SshLanBackAnswer @('% Unknown command'))) 'a router says nothing about the way back'

    # --- what is sent there ---
    $hk = 'ssh-ed25519 ' + ('A' * 68); $meta = '# ssh-lan mac=02-00-00-00-00-01 hostkey=SHA256:' + ('A' * 43) + ' name=' + ('n' * 15)
    $cmd = Get-SshLanBackCommand -Os 'Windows' -Set -Name ('n' * 15) -User 'dom\someone with a name' -Ip '192.0.2.123' -KeyName 'id_ed25519_lan' -HostKeyLine $hk -Meta $meta
    Assert-True ($cmd.Length -lt 8000) "it fits in one command line of Windows: $($cmd.Length)"
    $ps = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(($cmd -split ' ')[-1]))
    $e = $null; [void][Management.Automation.Language.Parser]::ParseInput($ps, [ref]$null, [ref]$e); Assert-Equal @($e | Where-Object { $_ }).Count 0 "it is valid PowerShell: $e"
    Assert-True ($ps -match [regex]::Escape('"dom\someone with a name"')) 'a user name with spaces is in quotes'
    foreach ($bad in @{ Name = 'a;b' }, @{ User = "a';b" }, @{ Ip = '1.2.3.4;x' }, @{ KeyName = '..\x y' }) { $arg = @{ Os = 'Windows'; Name = 'me'; User = 'amy'; Ip = '192.0.2.5'; KeyName = 'k' }; foreach ($k in $bad.Keys) { $arg[$k] = $bad[$k] }; Assert-Throws { Get-SshLanBackCommand @arg } "refused: $($bad.Values)" }
    Assert-True ((Get-SshLanBackCommand -Os 'Linux' -Name 'me' -User 'amy' -Ip '192.0.2.5' -KeyName 'k' -HostKeyLine "x'; rm -rf ~" -Meta '$(id)') -notmatch 'rm -rf|\$\(id\)') 'values that are not what they should be are left out'

    # the Windows script really run here, in a home of its own: the config it writes (the login itself fails: there is no such server)
    $cfg = Join-Path $box '.ssh\config'
    function Back([switch]$Set) { $env:SSH_CONNECTION = '192.0.2.200 5000 192.0.2.6 22'; $c = Get-SshLanBackCommand -Os 'Windows' -Set:$Set -Name 'me' -User 'amy' -Ip '192.0.2.5' -KeyName 'id_ed25519_lan' -Meta '# ssh-lan name=me'; $env:SSH_CONNECTION = '127.0.0.1 5000 127.0.0.1 22'; try { @(& powershell.exe -NoProfile -NonInteractive -EncodedCommand ($c -split ' ')[-1]) } finally { $env:SSH_CONNECTION = $null } }
    Assert-Equal (ConvertFrom-SshLanBackAnswer (Back)).Fault 'none' 'checking changes nothing and says there is no name yet'
    Assert-True (-not (Test-Path $cfg)) 'no file was made by a check'
    [IO.File]::WriteAllText($cfg, "Host other`n  HostName 192.0.2.9`n  User x`n")
    $a = ConvertFrom-SshLanBackAnswer (Back -Set)
    Assert-Equal $a.Name 'me' 'the name it uses'; Assert-Equal $a.Ip '127.0.0.1' 'the address this PC really came from wins over the one it was told'
    $t = [IO.File]::ReadAllText($cfg)
    Assert-True ($t -match '(?s)^Host other\n  HostName 192\.0\.2\.9\n  User x\s+Host me\r?\n  HostName 127\.0\.0\.1\r?\n  User amy\r?\n  IdentityFile ~/\.ssh/id_ed25519_lan\r?\n  IdentitiesOnly yes') "the other name stays, the new one is behind it: $t"
    Assert-True (Test-Path (Join-Path $box '.ssh\id_ed25519_lan.pub')) 'it made its key'
    [void](Back -Set); Assert-Equal ([regex]::Matches([IO.File]::ReadAllText($cfg), '(?m)^Host me\s*$').Count) 1 'a second time: still one block'
    [IO.File]::WriteAllText($cfg, "Host me`n  HostName 192.0.2.77`n  User work`n  IdentityFile ~/.ssh/work`n")
    Assert-Equal (ConvertFrom-SshLanBackAnswer (Back -Set)).Name 'me-lan' 'a name that person already uses is not taken'
    Assert-True ([IO.File]::ReadAllText($cfg) -match '(?s)^Host me\n  HostName 192\.0\.2\.77\n  User work\n  IdentityFile ~/\.ssh/work\s+Host me-lan') 'and not changed'
    [IO.File]::WriteAllText($cfg, "Host me`n  HostName 192.0.2.77`n  User old`n  IdentityFile ~/.ssh/id_ed25519_lan`n  ForwardAgent yes`n`nHost z`n  User q`n")
    [void](Back -Set); $t = [IO.File]::ReadAllText($cfg)
    Assert-True ($t -match '(?s)^Host me\n  HostName 127\.0\.0\.1\n  User amy\n  IdentityFile ~/\.ssh/id_ed25519_lan\n  ForwardAgent yes\n\nHost z\n  User q') "a new address goes into the block it made, the person's own lines stay: $t"

    # two PCs with one name: the second does not take the first one's place, and never answers for it
    $h1 = 'hostkey=SHA256:' + ('A' * 43); $h2 = 'hostkey=SHA256:' + ('B' * 43)
    [IO.File]::WriteAllText($cfg, "Host me`n  HostName 192.0.2.77`n  User one`n  IdentityFile ~/.ssh/id_ed25519_lan`n  # ssh-lan $h1`n")
    function Back2([switch]$Set, $Meta) { $c = Get-SshLanBackCommand -Os 'Windows' -Set:$Set -Name 'me' -User 'amy' -Ip '192.0.2.5' -KeyName 'id_ed25519_lan' -Meta $Meta; $env:SSH_CONNECTION = '127.0.0.1 5000 127.0.0.1 22'; try { ConvertFrom-SshLanBackAnswer @(& powershell.exe -NoProfile -NonInteractive -EncodedCommand ($c -split ' ')[-1]) } finally { $env:SSH_CONNECTION = $null } }
    Assert-Equal (Back2 -Meta "# ssh-lan $h2").Fault 'none' 'the other PC of that name has no name there yet'
    Assert-Equal (Back2 -Set -Meta "# ssh-lan $h2").Name 'me-lan' 'it gets one of its own'
    Assert-True ([IO.File]::ReadAllText($cfg) -match '(?s)^Host me\n  HostName 192\.0\.2\.77\n  User one') 'the first keeps its name'
    [IO.File]::WriteAllText($cfg, "Host me`n  HostName 192.0.2.77`n  User one`n  IdentityFile ~/.ssh/id_ed25519_lan`n")
    Assert-Equal (Back2 -Meta "# ssh-lan $h1").Fault 'moved' 'it still points at an old address: not taken for an answer'
    [IO.File]::WriteAllText($cfg, "ServerAliveInterval 5`n`nHost *`n  User root`n")
    [void](Back2 -Set -Meta "# ssh-lan $h1")
    Assert-True ([IO.File]::ReadAllText($cfg) -match '(?s)^ServerAliveInterval 5\s+Host me\r?\n.*Host \*\n  User root') 'in front of the lines about every machine, or their user would win'

    # --- the same here ---
    Assert-True ((Add-SshLanHostBlock "Host a`n  User x`n`nMatch all`n  User y`n" 'Host new') -match '(?s)^Host a\n  User x\n\nHost new\s+Match all') 'before Match'
    Assert-True ((Add-SshLanHostBlock "Host a`n  User x`n" 'Host new') -match '(?s)^Host a\n  User x\s+Host new\s*$') 'otherwise at the end'
    [IO.File]::WriteAllText($cfg, "Host nas vm`n  Hostname 192.0.2.9`n  IdentityFile ~/.ssh/id_rsa`n")
    Assert-Equal (Get-SshLanFreeAlias 'nas' '192.0.2.30' '') 'nas-30' "a name written with 'Hostname' is taken too"
    Assert-True ((Get-SshLanFreeAlias 'vm' '192.0.2.30' '') -ne 'vm') 'so is the second name on a Host line'
    [IO.File]::WriteAllText($cfg, "Host own`n  HostName 192.0.2.20`n  IdentityFile ~/.ssh/id_rsa`n`nHost app`n  HostName 192.0.2.20`n  IdentityFile ~/.ssh/id_ed25519_lan`n")
    Assert-Equal (Get-SshLanPairedHosts)['192.0.2.20'].Alias 'app' 'of two names for one machine, the one this app made'
    [IO.File]::WriteAllText($cfg, "Host me`n  HostName 127.0.0.1`n  IdentityFile ~/.ssh/id_ed25519_lan`n")

    # --- which names are this app's own ---
    Assert-True (Get-SshLanPairedHosts)['127.0.0.1'].Ours 'made by this app: its own key'
    [IO.File]::WriteAllText($cfg, "Host git`n  HostName 192.0.2.50`n  User git`n  IdentityFile ~/.ssh/id_rsa`n")
    Assert-True (-not (Get-SshLanPairedHosts)['192.0.2.50'].Ours) 'a name the person made'
    [IO.File]::WriteAllText($cfg, "Host nas`n  HostName 192.0.2.9`n  User root`n  Port 2222`n")
    Assert-Equal (Get-SshLanFreeAlias 'nas' '192.0.2.9' '') 'nas-9' 'a name written without a key is the person''s as well, even at the same address'
    [IO.File]::WriteAllText($cfg, "Host me`r`n  HostName 127.0.0.1`r`n  IdentityFile ~/.ssh/id_ed25519_lan`r`n`r`n")
    Assert-True (Get-SshLanPairedHosts)['127.0.0.1'].Ours 'and with Windows line ends'
    Assert-Equal (ConvertFrom-SshLanBackAnswer @('SSHLAN name= ip=192.0.2.5 rc=-4 from=', 'disk full')).Fault 'files' 'it could not write its settings'

    # --- an identity that changed: asked, unless it is the one from the pairing ---
    $script:Live = 'SHA256:' + ('B' * 43); $script:Asked = 0; $ask = { param($Text) $script:Asked++; $false }
    function Get-SshLanRemoteHostKey { $script:Live }
    Assert-True (Confirm-SshLanHostKey '192.0.2.61' 'x@192.0.2.61' -Ask $ask) 'nothing known about it: go on'
    Assert-True (Confirm-SshLanHostKey '192.0.2.61' 'x@192.0.2.61' -Pin $script:Live -Ask $ask) 'the one from the pairing: go on'
    Assert-Equal $script:Asked 0 'and nobody is asked'
    Assert-True (-not (Confirm-SshLanHostKey '192.0.2.61' 'x@192.0.2.61' -Pin ('SHA256:' + ('A' * 43)) -Ask $ask)) 'another machine at that address: no means no'
    Assert-Equal $script:Asked 1 'and it was asked'

    # --- what the firewall takes ---
    foreach ($ok in '192.0.2.0/24', '192.0.2.7', '100.64.0.0/255.192.0.0', 'LocalSubnet') { Assert-True (Test-SshLanRangeText $ok) "a range: $ok" }
    foreach ($no in '100.64.0.0/255', '192.0.2.0/33', '300.1.1.1', 'x', '') { Assert-True (-not (Test-SshLanRangeText $no)) "not a range: $no" }

    # --- what keeps others out of this PC ---
    $f = @{ Ip = '192.0.2.20'; Service = 'Running'; Listening = $true; FirewallOn = $true; RuleOn = $true; Covers = $true; OpenRule = $false; BlockAll = $false; PolicyOnly = $false; BlockRules = @(); Others = @() }
    function Why([hashtable]$Change) { $x = $f.Clone(); foreach ($k in $Change.Keys) { $x[$k] = $Change[$k] }; @(Get-SshLanInboundWhy $x) }
    Assert-Equal @(Why @{}).Count 0 'nothing in the way: nothing said'
    Assert-True ((Why @{ Service = '' }) -match 'ยังไม่ได้ติดตั้ง') 'no server'
    Assert-True ((Why @{ Service = 'Stopped' }) -match 'ปิดรับ SSH') 'switched off'
    Assert-True ((Why @{ Covers = $false }) -match '192\.0\.2\.20') 'the firewall does not know that address'
    Assert-True ((Why @{ BlockAll = $true }) -match 'ขาเข้าทุกอย่าง') 'Windows blocks all incoming'
    Assert-True ((Why @{ PolicyOnly = $true }) -match 'บริษัท') 'a company policy'
    Assert-True ((Why @{ BlockRules = @('no ssh') }) -match 'no ssh') 'a rule that blocks'
    Assert-True ((Why @{ Others = @('Some AV') }) -match 'Some AV') 'a firewall of an antivirus'
    Assert-Equal @(Why @{ FirewallOn = $false; Covers = $false; RuleOn = $false }).Count 0 'the firewall is off: it is not what stops anyone'
    foreach ($c in @(@('', $true), @('*', $true), @('22', $true), @('20-25,80', $true), @('80,443', $false), @('220', $false), @('RPC', $false))) { Assert-Equal (Test-SshLanPortInList $c[0] 22) $c[1] "ports '$($c[0])'" }
    $real = Get-SshLanInboundFacts '192.0.2.20'; Assert-True ($real.ContainsKey('BlockAll')) 'reading this PC works'

    # --- a machine that moved: its new address instead of the old one ---
    Assert-Equal ((Get-SshLanAllowAfterMove @('192.0.2.0/255.255.255.0', '100.64.0.5') '100.64.0.5' '100.64.0.9') -join ',') '192.0.2.0/255.255.255.0,100.64.0.9/32' 'the old one goes, the new one comes'
    Assert-True ($null -eq (Get-SshLanAllowAfterMove @('192.0.2.0/24') '192.0.2.5' '192.0.2.9')) 'covered by the range: nothing to do'
    Assert-True ($null -eq (Get-SshLanAllowAfterMove @('192.0.2.0/24') '100.64.0.5' '100.64.0.9')) 'it was never let in on its own: not let in now either'

    $o = Get-SshLanAllowOnReopen @('192.0.2.0/255.255.255.0', '192.0.2.7', '100.64.0.5', '100.64.0.0/255.192.0.0', '10.9.8.0/255.255.255.0') '192.0.2.0/24'
    Assert-Equal ($o.Kept -join ',') '100.64.0.5/32,100.64.0.0/255.192.0.0' 'opened again for the LAN: a paired machine and Tailscale stay'
    Assert-Equal ($o.Left -join ',') '10.9.8.0/255.255.255.0' 'another range goes, and is said'
    Assert-Equal @((Get-SshLanAllowOnReopen @('192.0.2.7', '100.64.0.5') '192.0.2.20/32').Kept).Count 0 'one machine chosen: only that one'

    # --- the key file: a line that was switched off does not count as there ---
    $kf = Join-Path $box 'keys'; [IO.File]::WriteAllText($kf, "# ssh-ed25519 AAAA one`n")
    Assert-True (Add-SshLanKeyLine -Path $kf -Key 'ssh-ed25519 AAAA one') 'added behind the disabled line'
    Assert-True (-not (Add-SshLanKeyLine -Path $kf -Key 'ssh-ed25519 AAAA one')) 'and only once'

    # --- installing the server: words for what Windows answers ---
    Assert-True ((Get-SshLanInstallWhy 'failed 0x800F0954' $false) -match 'บริษัท') 'updates from a company server'
    Assert-True ((Get-SshLanInstallWhy 'failed 0x8024402C' $false) -match 'อินเทอร์เน็ต') 'no internet'
    Assert-True ((Get-SshLanInstallWhy '' $true) -match 'รีสตาร์ท') 'a restart is needed'
} finally { $env:USERPROFILE = $was; $env:SSH_LAN_DATA_DIR = $wasData; Remove-Item -LiteralPath $box -Recurse -Force -ErrorAction SilentlyContinue }
'link ok'
