# --- does it really connect? both ways, proven by logging in ---
# dot-sourced by ssh-lan.ps1 after its own functions
#
# A name in ~/.ssh/config says a machine was paired once. It says nothing about today: the key may be gone from the other side, the
# firewall may know an older address, the service may be off. So every paired machine is really logged in to, and over that same
# connection it is asked to log in back here. What the app shows as connected is what those two logins answered.

# why ssh did not get in, from its own words: '' = it got in
function Get-SshLanLinkFault([int]$Code, [string]$Text) {
    # 255 is ssh's own answer for "never got in"; anything else came from the other machine, so the door was open
    if ($Code -ne 255 -and $Code -ne -1) { return '' }
    if ($Text -match '(?i)IDENTIFICATION HAS CHANGED|Host key verification failed') { return 'hostkey' }
    if ($Text -match '(?i)Bad owner or permissions|UNPROTECTED PRIVATE KEY|bad permissions|Bad configuration option|bad configuration options') { return 'files' }
    if ($Text -match '(?i)Too many authentication failures') { return 'key' }
    if ($Text -match '(?i)Permission denied') { return 'key' }
    if ($Text -match '(?i)Connection ?refused') { return 'refused' }
    if ($Text -match '(?i)Could not resolve hostname|Name or service not known') { return 'name' }
    if ($Text -match '(?i)No route to host|Network is unreachable|(Host|Network)(Unreachable|Down)') { return 'route' }
    if ($Text -match '(?i)timed ?out|Unknown error') { return 'timeout' }
    if ($Text -match '(?i)Connection ?(reset|closed|aborted)|kex_exchange_identification|banner exchange') { return 'closed' }
    if ($Code -eq -1) { return 'timeout' }
    return 'other'
}

# the reason in words, and what puts it right. Way 'out' = this PC -> that machine, 'in' = that machine -> this PC
function Get-SshLanLinkWhy([string]$Way, [string]$Fault) {
    $t = if ($Way -eq 'out') {
        @{
            key     = @('เครื่องนั้นไม่รับกุญแจของเครื่องนี้ (กุญแจถูกลบ หรือชื่อผู้ใช้ไม่ตรง)', 'กด "จับคู่…" แล้วใส่รหัสผ่านของเครื่องนั้นหนึ่งครั้ง ถ้าเครื่องนั้นปิดรหัสผ่านไว้ ให้ใช้หน้า "ไม่ใช้รหัสผ่าน" แทน')
            hostkey = @('เครื่องที่ตอบอยู่ไม่ใช่ตัวเดิมที่จำไว้ (ลง Windows หรือ SSH ใหม่ หรือที่อยู่นี้เป็นเครื่องอื่นแล้ว)', 'ถ้าเพิ่งลงเครื่องนั้นใหม่ กด "ตรวจและซ่อม" แล้วยืนยันว่าเป็นเครื่องเดิม')
            refused = @('เครื่องนั้นเปิดอยู่ แต่ปิดรับ SSH', 'ที่เครื่องนั้น เปิดโปรแกรมนี้แล้วกด "เปิดรับ SSH"')
            timeout = @('เครื่องนั้นไม่ตอบที่พอร์ต 22: ไฟร์วอลล์ของเครื่องนั้นไม่ให้เครื่องนี้เข้า หรือเครื่องหลับอยู่', 'ที่เครื่องนั้น เปิดโปรแกรมนี้แล้วกด "เปิดรับ SSH" โดยเลือกวงบ้านนี้')
            route   = @('ไม่มีเส้นทางไปหาเครื่องนั้น (คนละวง หรือเครื่องปิดอยู่)', 'ตรวจว่าทั้งสองเครื่องต่อเราเตอร์ตัวเดียวกัน')
            name    = @('หาที่อยู่ของเครื่องนั้นไม่เจอ', 'กดสแกนใหม่ แล้วลองอีกครั้ง')
            closed  = @('เครื่องนั้นรับสายแล้ววางทันที (บริการ SSH ของเครื่องนั้นมีปัญหา หรือพักการรับชั่วคราว)', 'รอสักครู่แล้วลองใหม่ ถ้ายังเป็นอยู่ ให้เริ่มบริการ OpenSSH Server ที่เครื่องนั้นใหม่')
            files   = @('ไฟล์ตั้งค่าหรือกุญแจ SSH ของเครื่องนี้ใช้ไม่ได้ (สิทธิ์ของไฟล์ผิด หรือมีบรรทัดที่ ssh ไม่รู้จัก)', 'ดูข้อความของ ssh ด้านล่าง แล้วแก้ไฟล์ใน .ssh ของเครื่องนี้')
        }
    } else {
        @{
            key     = @('เครื่องนี้ไม่รับกุญแจของเครื่องนั้น', 'กด "ตรวจและซ่อม" เพื่อเพิ่มกุญแจของเครื่องนั้นให้')
            hostkey = @('เครื่องนั้นจำตัวตนเก่าของเครื่องนี้ไว้', 'กด "ตรวจและซ่อม" เพื่อแก้ให้ที่เครื่องนั้น')
            refused = @('เครื่องนี้ปิดรับ SSH อยู่', 'กด "เปิดรับ SSH" ที่หน้าหลักของเครื่องนี้')
            timeout = @('ไฟร์วอลล์ของเครื่องนี้ไม่ให้เครื่องนั้นเข้า', 'กด "ตรวจและซ่อม" เพื่อเพิ่มที่อยู่ของเครื่องนั้น')
            route   = @('เครื่องนั้นหาเส้นทางมาที่เครื่องนี้ไม่เจอ', 'ตรวจว่าทั้งสองเครื่องต่อเราเตอร์ตัวเดียวกัน')
            name    = @('เครื่องนั้นหาที่อยู่ของเครื่องนี้ไม่เจอ', 'กด "ตรวจและซ่อม" เพื่อตั้งชื่อเรียกที่เครื่องนั้นใหม่')
            moved   = @('เครื่องนั้นยังจำที่อยู่เก่าของเครื่องนี้', 'กด "ตรวจและซ่อม" เพื่อแก้ที่อยู่ให้ที่เครื่องนั้น')
            none    = @('เครื่องนั้นยังไม่ได้ตั้งให้เข้าเครื่องนี้', 'ถ้าต้องการให้เข้ากลับมาได้ กด "ตรวจและซ่อม"')
            closed  = @('เครื่องนี้รับสายแล้ววางทันที (บริการ SSH ของเครื่องนี้มีปัญหา หรือพักการรับชั่วคราว)', 'รอสักครู่แล้วลองใหม่ ถ้ายังเป็นอยู่ ปิดแล้วเปิดการรับ SSH ของเครื่องนี้ใหม่')
            files   = @('ไฟล์ตั้งค่าหรือกุญแจ SSH ของเครื่องนั้นใช้ไม่ได้', 'แก้ไฟล์ใน .ssh ของเครื่องนั้น (ดูข้อความของ ssh ด้านล่าง)')
        }
    }
    $w = $t[$Fault]
    if (-not $w) { $w = @('ssh เข้าไม่ได้ โดยไม่บอกสาเหตุที่รู้จัก', 'ดูข้อความของ ssh ด้านล่าง') }
    return [pscustomobject]@{ Why = $w[0]; Fix = $w[1] }
}

# ssh's own last line about it, for the log: without the decorations and warnings that say nothing
function Get-SshLanLinkSaid([string[]]$Lines) {
    $l = @($Lines | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -notmatch '^(@|\*\*|Warning: Permanently added|Offending|Add correct host key|debug1:)' })
    if ($l.Count) { return [string]$l[-1] }
    return ''
}

function Get-SshLanSshExe { Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe' }

# one login that does nothing: Fault '' = in
function Test-SshLanLogin([string]$Target, [string[]]$Options = @(), [int]$Seconds = 6) {
    $said = @(Invoke-SshLanNative (Get-SshLanSshExe) (@('-n', '-o', 'BatchMode=yes', '-o', "ConnectTimeout=$Seconds") + $Options + @($Target, 'exit')) (($Seconds + 9) * 1000) -WithError)
    $fault = Get-SshLanLinkFault $global:SshLanNativeExit ($said -join "`n")
    return [pscustomobject]@{ Ok = (-not $fault); Fault = $fault; Said = $(if ($fault) { Get-SshLanLinkSaid $said } else { '' }) }
}

# a yes/no question from the middle of the work: the window asks it on top of itself, the command line at the prompt
function Confirm-SshLanQuestion([string]$Text) {
    if (Get-Command Show-SshLanQuestion -ErrorAction SilentlyContinue) { return [bool](Show-SshLanQuestion $Text) }
    Write-Host $Text
    return ((Read-Host '  [y/N]') -match '^[yY]')
}

# is the machine that answers the one remembered for this address? A reinstalled PC, or a new one that was given an old address, is
# refused by ssh in words that look like a wrong password. $true = go on: nothing remembered, the same one, or the person said yes
# -Pin = the identity known from elsewhere; -Sure = the person has already agreed to this machine
function Confirm-SshLanHostKey([string]$Ip, [string]$Target, [int]$Port = 22, [string]$Pin = '', [switch]$Sure, [scriptblock]$Ask = { param($Text) Confirm-SshLanQuestion $Text }) {
    # nothing remembered about the address: nothing to compare, and a mere check leaves no trace
    $at = if ($Port -ne 22) { "[$Ip]:$Port" } else { $Ip }
    $known = @(Invoke-SshLanNative (Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe') @('-F', $at)).Count
    if (-not $known -and -not $Pin) { return $true }
    if ($known) {
        $try = Test-SshLanLogin $Target @('-o', 'StrictHostKeyChecking=accept-new', '-o', 'PreferredAuthentications=none', '-p', "$Port")
        if ($try.Fault -ne 'hostkey') { return $true }
    }
    $now = Get-SshLanRemoteHostKey $Ip $Port
    if (-not $known -and (-not $now -or $now -eq $Pin)) { return $true }
    # nobody can say yes to an identity that is not shown
    if (-not $now -and -not $Sure) { Write-Host " [!] เครื่องที่ $Ip ไม่ใช่ตัวเดิมที่จำไว้ และอ่านรหัสประจำเครื่องของมันไม่ได้ จึงยังไม่เปลี่ยนอะไร ลองอีกครั้ง"; return $false }
    $old = if ($Pin) { $Pin } else { "$(@(Get-SshLanKnownHostKeys $Ip $Port)[0])" }
    if (-not $Sure -and -not ($now -and $Pin -eq $now)) {
        if (-not (& $Ask "เครื่องที่ตอบอยู่ที่ $Ip มีรหัสประจำเครื่องไม่ตรงกับที่จำไว้`n`nเดิม: $(if ($old) { $old } else { 'ไม่ได้จดไว้' })`nตอนนี้: $now`n`nถ้าเพิ่งลง Windows หรือ SSH ของเครื่องนั้นใหม่ หรือเปลี่ยนเครื่อง เป็นเรื่องปกติ ตอบใช่เพื่อจำรหัสใหม่`nถ้าไม่ได้ทำอะไรกับเครื่องนั้น ตอบไม่ แล้วตรวจที่เครื่องนั้นก่อน`n`nให้จำรหัสใหม่ไหม")) { return $false }
    }
    Remove-SshLanKnownHost $Ip $Port
    Write-Host "  จำรหัสใหม่ของเครื่องที่ $Ip แล้ว"
    return $true
}

function Remove-SshLanKnownHost([string]$Ip, [int]$Port = 22) {
    [void](Invoke-SshLanNative (Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe') @('-R', $(if ($Port -ne 22) { "[$Ip]:$Port" } else { $Ip })))
}

# does the machine take a password at all? Asked without trying one. Not known counts as yes: the password window then says it
function Test-SshLanPasswordOffered([string]$Target) {
    $said = @(Invoke-SshLanNative (Get-SshLanSshExe) @('-n', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'PreferredAuthentications=none', $Target, 'exit') 15000 -WithError) -join ' '
    $m = [regex]::Match($said, 'Permission denied \(([^)]*)\)')
    return (-not $m.Success -or $m.Groups[1].Value -match 'password|keyboard-interactive')
}

# Windows or not, from the server's own greeting; what the scan knew when it says nothing in time. '' = not known
function Get-SshLanPeerOs([string]$Ip, [string]$Known = '') {
    $b = Get-SshLanSshBanner $Ip
    if (-not $b) { $b = @(Invoke-SshLanNative (Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keyscan.exe') @('-T', '4', $Ip) 12000 -WithError) -join ' ' }
    if ($b -match '(?i)for_windows') { return 'Windows' }
    if ($b -match 'SSH-') { return 'Linux' }
    return $Known
}

# --- the way back: what runs on the other machine ---

# the name this PC gets on another machine
function Get-SshLanOwnAlias {
    $n = ("$env:COMPUTERNAME".ToLower() -replace '[^a-z0-9-]', '-').Trim('-')
    # a name in Thai letters has none left: the end of the address stands in for it
    if (-not $n) { $n = 'pc-' + "$(Get-SshLanPrimaryLanIp)".Split('.')[-1]; $n = $n.TrimEnd('-') }
    return $n
}

# the identity this PC's SSH server shows, as the line that goes in a known_hosts file ('' when there is none yet)
function Get-SshLanOwnHostKeyLine {
    try {
        $l = "$(Get-Content -LiteralPath (Join-Path $env:ProgramData 'ssh\ssh_host_ed25519_key.pub') -TotalCount 1 -ErrorAction Stop)"
        if ($l -match '^(ssh-ed25519 [A-Za-z0-9+/=]+)') { return $Matches[1] }
    } catch { }
    return ''
}

# what is sent to the other machine. With -Set it gets a name for this PC in its ssh config (its own key, this PC's address as that
# machine sees it), then logs in here with that name. Without: only the login. It answers one line that starts with SSHLAN.
# A name that person already uses for something else is never touched: this PC is called <name>-lan there instead
function Get-SshLanBackCommand {
    param([string]$Os, [switch]$Set, [string]$Name = (Get-SshLanOwnAlias), [string]$User = (Get-SshLanLoginName), [string]$Ip = (Get-SshLanPrimaryLanIp),
        [string]$KeyName = $script:SshLanCfg.identityFile, [string]$HostKeyLine = '', [string]$Meta = '')
    if ($Name -notmatch '^[a-z0-9][a-z0-9-]{0,62}$') { throw "ชื่อเครื่องนี้ใช้เป็นชื่อเรียกไม่ได้: $Name" }
    if (-not (Test-SshLanUserName $User)) { throw "ชื่อผู้ใช้ของเครื่องนี้ใช้ไม่ได้: $User" }
    if ($KeyName -notmatch '^[A-Za-z0-9._-]+$') { throw 'ชื่อไฟล์กุญแจไม่ถูกต้อง' }
    if ("$Ip" -notmatch '^(\d{1,3}(\.\d{1,3}){3})?$') { throw "ที่อยู่ของเครื่องนี้ไม่ถูกต้อง: $Ip" }
    if ($HostKeyLine -and $HostKeyLine -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+$') { $HostKeyLine = '' }
    if ($Meta -and $Meta -notmatch '^# ssh-lan [A-Za-z0-9=:+/._ -]+$') { $Meta = '' }
    $who = if ($User -match '\s') { '"' + $User + '"' } else { $User }
    if ($Os -match '(?i)windows') {
        $q = { param($s) "'" + ("$s" -replace "'", "''") + "'" }
        $w = "`$ProgressPreference='SilentlyContinue';`$n=$(& $q $Name);`$u=$(& $q $who);`$a=$(& $q $Ip);`$i=$(& $q $KeyName);`$h=$(& $q $HostKeyLine);`$m=$(& $q $Meta);`$set=$(if ($Set) { 1 } else { 0 })`n" + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'back.win.template'))
        return 'powershell -NoProfile -NonInteractive -EncodedCommand ' + (ConvertTo-SshLanEncodedCommand ($w -replace "`r", ''))
    }
    $q = { param($s) "'" + ("$s" -replace "'", "'\''") + "'" }
    $sh = "n=$(& $q $Name); U=$(& $q $who); A=$(& $q $Ip); i=$(& $q $KeyName); h=$(& $q $HostKeyLine); M=$(& $q $Meta); set=$(if ($Set) { 1 } else { 0 })`n" + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'back.sh.template'))
    # as one argument to sh: the login shell there may be fish or csh, which read none of this
    return "sh -c " + (& $q ($sh -replace "`r", ''))
}

# reads what the other machine answered. Fault '' = it got in here; 'none' = it has no name for this PC
function ConvertFrom-SshLanBackAnswer([string[]]$Lines) {
    $all = @($Lines | ForEach-Object { "$_" })
    for ($i = 0; $i -lt $all.Count; $i++) {
        if ($all[$i] -notmatch '^SSHLAN name=(\S*) ip=(\S*) rc=(-?\d+)(?: from=([0-9.]*))?') { continue }
        $name = $Matches[1]; $ip = $Matches[2]; $rc = [int]$Matches[3]; $from = "$($Matches[4])"
        if ($rc -eq -2) { return [pscustomobject]@{ Ok = $false; Fault = 'none'; Name = ''; Ip = $ip; From = $from; Said = '' } }
        # it could not write its settings file: the line after says why
        if ($rc -eq -4) { return [pscustomobject]@{ Ok = $false; Fault = 'files'; Name = ''; Ip = $ip; From = $from; Said = "$($all[$i + 1])" } }
        if ($rc -eq -3) { return [pscustomobject]@{ Ok = $false; Fault = 'moved'; Name = $name; Ip = $ip; From = $from; Said = '' } }
        $rest = @($all | Select-Object -Skip ($i + 1))
        $fault = Get-SshLanLinkFault $rc ($rest -join "`n")
        return [pscustomobject]@{ Ok = (-not $fault); Fault = $fault; Name = $name; Ip = $ip; From = $from; Said = $(if ($fault) { Get-SshLanLinkSaid $rest } else { '' }) }
    }
    # it is a machine that runs neither PowerShell nor a normal shell (a router, a camera): nothing can be said about the way back
    return $null
}

# over a way out that works (a name in ssh config): the other machine logs in here. $null = it cannot be asked
function Test-SshLanBack([string]$Alias, [string]$Os, [switch]$Set) {
    $extra = @{}
    # who this PC is goes along every time: the name over there may belong to another PC that is called the same
    $line = Get-SshLanOwnHostKeyLine
    $id = if ($line) { Get-SshLanKeyFingerprint "x $line" }
    if (-not $Set) { $extra.Meta = Format-SshLanHostMeta '' $id '' }
    else {
        $mac = ''; try { $me = Get-SshLanPrimaryLanIp; $ix = (Get-NetIPAddress -AddressFamily IPv4 -IPAddress $me -ErrorAction Stop).InterfaceIndex; $mac = [string](Get-NetAdapter -InterfaceIndex $ix -ErrorAction Stop).MacAddress } catch { }
        $extra.HostKeyLine = $line
        $extra.Meta = Format-SshLanHostMeta $mac $id (Get-SshLanOwnAlias)
    }
    $cmd = Get-SshLanBackCommand -Os $Os -Set:$Set @extra
    return ConvertFrom-SshLanBackAnswer @(Invoke-SshLanNative (Get-SshLanSshExe) @('-n', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', $Alias, $cmd) 40000 -WithError)
}

# --- what on this PC keeps another machine out (read only) ---

# facts first, words after: the words are tested without a firewall
function Get-SshLanInboundFacts([string]$Ip = '') {
    $f = @{ Ip = $Ip; Service = ''; Listening = $false; FirewallOn = $true; RuleOn = $false; Covers = $null; OpenRule = $false; BlockAll = $false; PolicyOnly = $false; BlockRules = @(); Others = @() }
    $svc = Get-Service sshd -ErrorAction SilentlyContinue
    if ($svc) { $f.Service = "$($svc.Status)" }
    try { $f.Listening = [bool]@([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq 22 }).Count } catch { }
    try {
        $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        $f.RuleOn = [bool]($rule -and "$($rule.Enabled)" -eq 'True')
        if ($f.RuleOn -and $Ip) { $f.Covers = -not (Get-SshLanAllowAfterAdd @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" }) $Ip) }
        $f.OpenRule = [bool]@(Get-SshLanOpenSshRules).Count
    } catch { }
    try {
        $fw = New-Object -ComObject HNetCfg.FwPolicy2
        $now = [int]$fw.CurrentProfileTypes
        $f.FirewallOn = Test-SshLanFirewallOn
        foreach ($bit in 1, 2, 4) { if (($now -band $bit) -and $fw.FirewallEnabled($bit) -and $fw.BlockAllInboundTraffic($bit)) { $f.BlockAll = $true } }
        # 1 = a company policy decides and leaves this PC's own rules out
        $f.PolicyOnly = [int]$fw.LocalPolicyModifyState -eq 1
        $f.BlockRules = @(foreach ($r in $fw.Rules) {
            if (-not $r.Enabled -or $r.Direction -ne 1 -or $r.Action -ne 0 -or -not ($r.Profiles -band $now)) { continue }
            if ($r.Protocol -ne 6 -and $r.Protocol -ne 256) { continue }
            $app = "$($r.ApplicationName)"
            if ($app -and $app -notmatch '(?i)\\sshd\.exe$') { continue }
            # a rule for one service or one store app is not about SSH
            if (-not $app -and ("$($r.serviceName)" -or ($r.PSObject.Properties['LocalAppPackageId'] -and $r.LocalAppPackageId))) { continue }
            if (-not (Test-SshLanPortInList "$($r.LocalPorts)" 22)) { continue }
            # without a program and without a port it would block everything: only then with any address
            if (-not $app -and "$($r.LocalPorts)" -in '', '*' -and "$($r.RemoteAddresses)" -notin '', '*') { continue }
            [string]$r.Name
        })
    } catch { }
    # an antivirus with a firewall of its own (not on Windows Server, where nothing answers this)
    try { $f.Others = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName FirewallProduct -ErrorAction Stop | Where-Object { [int]$_.productState -band 0x1000 } | ForEach-Object { [string]$_.displayName }) } catch { }
    return $f
}

function Test-SshLanPortInList([string]$List, [int]$Port) {
    if ($List -in '', '*') { return $true }
    foreach ($p in $List -split ',') {
        if ($p.Trim() -match '^(\d+)(?:-(\d+))?$') { $to = if ($Matches[2]) { [int]$Matches[2] } else { [int]$Matches[1] }; if ($Port -ge [int]$Matches[1] -and $Port -le $to) { return $true } }
    }
    return $false
}

# the lines for the log; empty = nothing here stands in the way
function Get-SshLanInboundWhy($F) {
    $l = New-Object 'System.Collections.Generic.List[string]'
    if (-not $F.Service) { $l.Add('เครื่องนี้ยังไม่ได้ติดตั้ง OpenSSH Server กด "เปิดรับ SSH" ที่หน้าหลัก โปรแกรมจะติดตั้งให้'); return $l.ToArray() }
    if ($F.Service -ne 'Running') { $l.Add('เครื่องนี้ปิดรับ SSH อยู่ กด "เปิดรับ SSH" ที่หน้าหลัก'); return $l.ToArray() }
    if (-not $F.Listening) { $l.Add('บริการ SSH ทำงานอยู่แต่ไม่ได้รอรับที่พอร์ต 22 (sshd_config อาจตั้งพอร์ตอื่นไว้)') }
    if ($F.FirewallOn) {
        if ($F.BlockAll) { $l.Add('Windows ตั้งให้กั้นการเชื่อมต่อขาเข้าทุกอย่าง แม้มีกฎอนุญาต: เอาเครื่องหมายถูกออกที่ ความปลอดภัยของ Windows > ไฟร์วอลล์ > เครือข่ายที่ใช้อยู่ > "บล็อกการเชื่อมต่อขาเข้าทั้งหมด"') }
        if ($F.PolicyOnly) { $l.Add('ไฟร์วอลล์ของเครื่องนี้ถูกกำหนดโดยบริษัท กฎที่โปรแกรมนี้เพิ่มจึงไม่มีผล: ให้ผู้ดูแลระบบอนุญาตพอร์ต 22 ในวง LAN') }
        foreach ($r in @($F.BlockRules)) { $l.Add("มีกฎไฟร์วอลล์ที่กั้น SSH ไว้ และกฎกั้นชนะกฎอนุญาตเสมอ: `"$r`"") }
        if (-not $F.RuleOn -and -not $F.OpenRule) { $l.Add('ไฟร์วอลล์ยังไม่ได้เปิดให้ใครเข้า SSH กด "เปิดรับ SSH" ที่หน้าหลัก') }
        elseif ($F.RuleOn -and $F.Ip -and $F.Covers -eq $false -and -not $F.OpenRule) { $l.Add("ไฟร์วอลล์ไม่ได้อนุญาต $($F.Ip) (ที่อยู่ของเครื่องนั้นอาจเปลี่ยนไปจากตอนจับคู่)") }
    }
    foreach ($o in @($F.Others)) { $l.Add("$o มีไฟร์วอลล์ของตัวเอง ถ้าเครื่องอื่นยังเข้าไม่ได้ ให้อนุญาตพอร์ต 22 ในโปรแกรมนั้นด้วย") }
    return $l.ToArray()
}

# --- making the way back work, and saying so only when it does ---

# the other machine's own public key, made there if it has none
function Get-SshLanPeerKey([string]$Target, [string]$Os, [string[]]$Options = @()) {
    $leaf = $script:SshLanCfg.identityFile
    $fetch = if ($Os -match '(?i)windows') {
        'powershell -NoProfile -EncodedCommand ' + (ConvertTo-SshLanEncodedCommand @"
`$ProgressPreference='SilentlyContinue'; `$k=Join-Path `$env:USERPROFILE '.ssh\$leaf'
if(-not(Test-Path "`$k.pub")){New-Item -Force -ItemType Directory (Split-Path `$k)|Out-Null; Start-Process ssh-keygen -ArgumentList '-q','-t','ed25519','-N','""','-f',('"'+`$k+'"') -NoNewWindow -Wait}
Get-Content "`$k.pub" -TotalCount 1
"@)
    } else {
        # chmod: a home folder that hands its own access list down (a NAS, a shared machine) leaves a new key readable, and ssh then refuses it
        "mkdir -p ~/.ssh; test -f ~/.ssh/$leaf.pub || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/$leaf; chmod 600 ~/.ssh/$leaf; head -n1 ~/.ssh/$leaf.pub"
    }
    # the target may have to make its first key here, which takes a moment
    $line = ConvertTo-SshLanKeyLine "$(@(Invoke-SshLanNative (Get-SshLanSshExe) (@('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8') + $Options + @($Target, $fetch)) 20000) | Select-Object -First 1)"
    if (Test-SshLanPublicKeyLine $line) { return $line }
    return ''
}

# that machine's key goes in here, it gets a name for this PC, and then it really logs in. $true only when that login worked
function Enable-SshLanBack([string]$Alias, [string]$Ip, [string]$Os, [string]$PubKey = '') {
    if (-not $PubKey) { $PubKey = Get-SshLanPeerKey $Alias $Os }
    if (-not $PubKey) { Write-Host ' [!] อ่านกุญแจของเครื่องนั้นไม่ได้ จึงยังให้เครื่องนั้นเข้ามาไม่ได้'; return $false }
    $in = Add-SshLanPeerHere $PubKey $Ip
    if (-not $in -and -not (Get-Service sshd -ErrorAction SilentlyContinue)) { Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = 'none' }; return $false }
    Write-Host 'กำลังให้เครื่องนั้นลองเข้าเครื่องนี้จริง...'
    $b = Test-SshLanBack $Alias $Os -Set
    # a PC on cable and Wi-Fi at once is reached at one address and comes in from the other: that one is let in as well, nothing wider
    if ($b -and $b.Fault -eq 'timeout' -and $b.From -and $b.From -ne $Ip -and (Add-SshLanFirewallPeer $b.From)) { $b = Test-SshLanBack $Alias $Os -Set }
    return (Write-SshLanBackResult $Alias $Ip $b)
}

function Write-SshLanBackResult([string]$Alias, [string]$Ip, $B) {
    if (-not $B) { Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = '' }; Write-Host " [!] ขากลับ: เครื่อง $Alias ไม่ส่งผลกลับมา จึงยังไม่รู้ว่าเครื่องนั้นเข้ามาได้ไหม (ไม่ใช่ Windows/Linux หรือตอบช้าเกินไป)"; return $false }
    if ($B.Ok) {
        Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = 'ok'; Name = $B.Name }
        Write-Host " [✓] ขากลับ (เครื่องนั้น → เครื่องนี้): ลองเข้าจริงแล้ว ใช้ได้ ที่เครื่องนั้นพิมพ์  ssh $($B.Name)"
        return $true
    }
    $w = Get-SshLanLinkWhy 'in' $B.Fault
    Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = $B.Fault; Name = $B.Name }
    Write-Host " [!] ขากลับ (เครื่องนั้น → เครื่องนี้): ยังเข้าไม่ได้ — $($w.Why)"
    $here = if ($B.Fault -in 'timeout', 'refused', 'closed') { @(Get-SshLanInboundWhy (Get-SshLanInboundFacts $Ip)) } else { @() }
    if ($here.Count) { foreach ($x in $here) { Write-Host "     $x" } } else { Write-Host "     $($w.Fix)" }
    if ($B.Said) { Write-Host "     ssh ที่เครื่องนั้นบอกว่า: $($B.Said)" }
    return $false
}

# --- what is known about each paired machine, by its name in ssh config ---

function Get-SshLanLinksPath { Join-Path (Initialize-SshLanDataDirectory) 'links.json' }

# name -> @{ Ip; Out; In; Name; Said; At }. Out/In: 'ok', a fault, 'none' (never set up) or '' (not known)
function Read-SshLanLinks {
    $map = @{}
    try {
        $path = Get-SshLanLinksPath
        if (Test-Path -LiteralPath $path) {
            foreach ($l in ConvertFrom-SshLanJsonList (Read-SshLanText $path)) {
                if (-not $l.Alias) { continue }
                $at = [datetime]::MinValue; [void][datetime]::TryParse([string]$l.At, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$at)
                $map[[string]$l.Alias] = @{ Ip = [string]$l.Ip; Out = [string]$l.Out; In = [string]$l.In; Name = [string]$l.Name; Said = [string]$l.Said; At = $at }
            }
        }
    } catch { }
    return $map
}

function Save-SshLanLink([string]$Alias, [hashtable]$Link) {
    if (-not $Alias) { return }
    # two pieces of work can finish at the same moment: one after the other, so neither answer is lost
    $lock = New-Object Threading.Mutex $false, 'Local\SshLanLinks'
    $held = $false
    try {
        try { $held = $lock.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $held = $true }
        $all = Read-SshLanLinks
        $Link.At = Get-Date
        $all[$Alias] = $Link
        $list = @(foreach ($k in $all.Keys) { if ($all[$k].At -gt (Get-Date).AddDays(-30)) { [pscustomobject]@{ Alias = $k; Ip = [string]$all[$k].Ip; Out = [string]$all[$k].Out; In = [string]$all[$k].In; Name = [string]$all[$k].Name; Said = [string]$all[$k].Said; At = $all[$k].At.ToString('o') } } })
        [IO.File]::WriteAllText((Get-SshLanLinksPath), (ConvertTo-Json @($list) -Depth 3), (New-Object Text.UTF8Encoding $false))
    } catch { } finally { if ($held) { $lock.ReleaseMutex() }; $lock.Dispose() }
}

# what a machine's link looks like to a person: Text, the colour's name and the longer reason. Untested is never shown as connected
function Get-SshLanLinkState($Link) {
    if (-not $Link -or -not $Link.Out) { return [pscustomobject]@{ State = 'unknown'; Text = 'ยังไม่ได้ทดสอบการเชื่อมต่อ'; Why = ''; Fix = '' } }
    if ($Link.Out -ne 'ok') { $w = Get-SshLanLinkWhy 'out' $Link.Out; return [pscustomobject]@{ State = 'fail'; Text = 'ต่อไม่ได้'; Why = $w.Why; Fix = $w.Fix } }
    switch ($Link.In) {
        'ok' { return [pscustomobject]@{ State = 'both'; Text = 'ต่อได้สองทาง'; Why = ''; Fix = '' } }
        { $_ -in '', 'none' } { return [pscustomobject]@{ State = 'out'; Text = 'ต่อได้: เครื่องนี้เข้าเครื่องนั้น'; Why = ''; Fix = '' } }
    }
    $w = Get-SshLanLinkWhy 'in' $Link.In
    return [pscustomobject]@{ State = 'half'; Text = 'ต่อได้ทางเดียว'; Why = $w.Why; Fix = $w.Fix }
}

# is an answer still good? One that worked for ten minutes, one that did not for two (it may have been put right meanwhile)
function Test-SshLanLinkFresh($Link, [string]$Ip, [datetime]$Now = (Get-Date)) {
    if (-not $Link -or -not $Link.Out -or $Link.Ip -ne $Ip) { return $false }
    $good = $Link.Out -eq 'ok' -and $Link.In -in 'ok', 'none', ''
    return ($Now - $Link.At).TotalMinutes -lt $(if ($good) { 10 } else { 2 })
}

# this PC's own test logins are not "a session someone has open": the map leaves these addresses out while they run
function Set-SshLanProbing([string]$Ip) { [Environment]::SetEnvironmentVariable('SSH_LAN_PROBING', $(if ($Ip) { $Ip } else { $null })) }

# try one paired machine both ways and remember the answer. The way back is only asked of machines this app paired
function Test-SshLanLink($Pair, [string]$Ip, [string]$Os, $Was = $null, [switch]$OutOnly) {
    Set-SshLanProbing $Ip
    try {
        # one knock first, for a name this app made: Windows' ssh can sit for half a minute on a door that does not answer
        $door = if ($Pair.Ours) { Get-SshLanPortState $Ip $Pair.Port 3000 } else { 'open' }
        $out = if ($door -eq 'open') { Test-SshLanLogin $Pair.Alias } else { [pscustomobject]@{ Ok = $false; Fault = $(if ($door -eq 'refused') { 'refused' } else { 'timeout' }); Said = '' } }
        $link = @{ Ip = $Ip; Out = $(if ($out.Ok) { 'ok' } else { $out.Fault }); In = ''; Name = ''; Said = $out.Said }
        # kept now: whatever happens to the way back, this much is known
        Save-SshLanLink $Pair.Alias $link
        if ($out.Ok -and $Pair.Ours -and $Os -and -not $OutOnly) {
            $b = Test-SshLanBack $Pair.Alias $Os
            # it came in before and does not now: most often one of the two has a new address from the router. Both ends are told, once
            if ($b -and -not $b.Ok -and $Was -and $Was.In -eq 'ok') {
                if ($Pair.HostKey) { Move-SshLanFirewallPeer ([string]$Was.Ip) $Ip }
                $b = Test-SshLanBack $Pair.Alias $Os -Set
            }
            if ($b) { $link.In = $(if ($b.Ok) { 'ok' } else { $b.Fault }); $link.Name = $b.Name; if ($b.Said) { $link.Said = $b.Said } }
        }
        Save-SshLanLink $Pair.Alias $link
        return $link
    } finally { Set-SshLanProbing '' }
}

# one more address of a machine that was let in; $true when the rule changed
function Add-SshLanFirewallPeer([string]$Ip) {
    if (-not (Test-SshLanAdmin) -or -not ((Test-SshLanPrivateIp $Ip) -or (Test-SshLanTailscaleAddress $Ip))) { return $false }
    try {
        $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if (-not $rule) { return $false }
        $new = Get-SshLanAllowAfterAdd @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" }) $Ip
        if (-not $new) { return $false }
        Set-NetFirewallRule -Name sshd-lan -RemoteAddress $new
        Write-Host "  ไฟร์วอลล์: เครื่องนั้นเข้ามาจากอีกที่อยู่หนึ่ง เพิ่ม $Ip ให้เข้าได้แล้ว"
        return $true
    } catch { return $false }
}

# a machine proven to be the same one has moved: the firewall lets in its new address instead of the old one, nothing wider
function Move-SshLanFirewallPeer([string]$From, [string]$To) {
    if (-not $From -or $From -eq $To -or -not (Test-SshLanAdmin) -or -not ((Test-SshLanPrivateIp $To) -or (Test-SshLanTailscaleAddress $To))) { return }
    try {
        $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if (-not $rule) { return }
        $new = Get-SshLanAllowAfterMove @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" }) $From $To
        if ($new) { Set-NetFirewallRule -Name sshd-lan -RemoteAddress $new }
    } catch { }
}

# $null = nothing to change: the old address was not let in on its own, or the new one is let in already
function Get-SshLanAllowAfterMove([string[]]$Existing, [string]$From, [string]$To) {
    $one = "^$([regex]::Escape($From))(/32|/255\.255\.255\.255)?$"
    if (-not @($Existing | Where-Object { $_ -match $one }).Count -or -not (Get-SshLanAllowAfterAdd $Existing $To)) { return $null }
    return @(@($Existing | Where-Object { $_ -notmatch $one }) + "$To/32")
}

# after a scan: every paired machine that is on and has no fresh answer. $Each gets the name after each one whose answer changed
function Update-SshLanLinks([object[]]$Devices, [scriptblock]$Each = $null) {
    $paired = @{}
    foreach ($p in (Get-SshLanPairedHosts).Values) { $paired[$p.Alias] = $p }
    $known = Read-SshLanLinks
    foreach ($d in @($Devices | Where-Object { $_ -and $_.Alias -and $_.Online })) {
        $p = $paired[[string]$d.Alias]
        if (-not $p -or (Test-SshLanLinkFresh $known[$p.Alias] ([string]$d.Ip))) { continue }
        # ranges the person marked "leave alone" are left alone here too
        if (-not @(Select-SshLanMayKnock @([string]$d.Ip)).Count) { continue }
        $was = Get-SshLanLinkState $known[$p.Alias]
        # one machine that cannot be tried must not keep the others from being tried
        try { $now = Get-SshLanLinkState (Test-SshLanLink $p ([string]$d.Ip) $(if ($d.Os) { [string]$d.Os } else { Get-SshLanPeerOs ([string]$d.Ip) }) $known[$p.Alias]) } catch { continue }
        if ($Each -and ($was.State -ne $now.State -or $was.Why -ne $now.Why)) { & $Each $p.Alias }
    }
}

# "check and repair": walks the way there and the way back, puts right what can be put right from this PC, and says what is left and
# where. Changing who may come in, or whom this PC trusts, is asked first (-Ask: text -> yes/no)
function Repair-SshLanLink {
    param([string]$Alias, [string]$Ip, [string]$User, [string]$Os, [string]$Mac = '', [string]$HostKey = '', [string]$Name = '', [scriptblock]$Ask = { param($Text) $false })
    $global:SshLanNeedAdmin = $false
    $pair = if ($Alias) { @((Get-SshLanPairedHosts).Values | Where-Object { $_.Alias -eq $Alias })[0] }
    if (-not $pair) {
        # nothing paired: still say it when the address belonged to another machine, or a pairing would be refused for no visible reason
        [void](Confirm-SshLanHostKey $Ip "$User@$Ip" -Ask $Ask)
        Test-SshLanReach $Ip $User ''
        return
    }
    Set-SshLanProbing $Ip
    try {
        Write-Host "1. ขาไป (เครื่องนี้ → $Alias)"
        # found at another address than the name says, and it is the same machine: the name goes along first
        if ($pair.HostName -ne $Ip -and $HostKey -and (Get-SshLanRemoteHostKey $Ip $pair.Port) -eq $HostKey) {
            if (Set-SshLanHostAddress $Alias $Ip $Mac $HostKey $Name) { Write-Host "     $Alias ย้ายจาก $($pair.HostName) มาที่ $Ip แก้ชื่อเรียกให้แล้ว" }
        }
        $live = if ($HostKey -or $pair.HostKey) { Get-SshLanRemoteHostKey $Ip $pair.Port }
        $pin = if ($pair.HostKey) { $pair.HostKey } else { $HostKey }
        $out = Test-SshLanLogin $Alias
        if ($out.Fault -eq 'hostkey' -and -not $live) { $live = Get-SshLanRemoteHostKey $Ip $pair.Port }
        if ($out.Fault -eq 'hostkey' -and -not $live) { Write-Host '     อ่านรหัสประจำเครื่องของเครื่องที่ตอบอยู่ไม่ได้ จึงยังไม่เปลี่ยนอะไร กดอีกครั้ง' }
        elseif ($out.Fault -eq 'hostkey' -or ($live -and $pin -and $live -ne $pin)) {
            Write-Host " [!] $((Get-SshLanLinkWhy 'out' 'hostkey').Why)"
            if ($live -and $live -eq $pin) { foreach ($h in @($pair.HostName, $Ip) | Select-Object -Unique) { Remove-SshLanKnownHost $h $pair.Port }; $yes = $true; Write-Host '     รหัสประจำเครื่องตรงกับตอนจับคู่ ที่ไม่ตรงคือของเครื่องเก่าที่เคยใช้ที่อยู่นี้ ลบให้แล้ว' }
            else {
                $yes = [bool](& $Ask "เครื่องที่ตอบอยู่ที่ $Ip มีรหัสประจำเครื่องไม่ตรงกับที่จำไว้`n`nเดิม: $(if ($pin) { $pin } else { 'ไม่ได้จดไว้' })`nตอนนี้: $live`n`nถ้าเพิ่งลง Windows หรือ SSH ของเครื่องนั้นใหม่ เป็นเรื่องปกติ ตอบใช่เพื่อจำรหัสใหม่`nถ้าไม่ได้ทำอะไรกับเครื่องนั้น ตอบไม่ แล้วตรวจที่เครื่องนั้นก่อน`n`nเป็นเครื่องเดิมใช่ไหม")
                if ($yes) {
                    foreach ($h in @($pair.HostName, $Ip) | Select-Object -Unique) { Remove-SshLanKnownHost $h $pair.Port }
                    [void](Set-SshLanHostAddress $Alias $Ip $Mac $live $Name)
                    Write-Host '     จำรหัสใหม่ของเครื่องนั้นแล้ว'
                } else { $out = [pscustomobject]@{ Ok = $false; Fault = 'hostkey'; Said = $out.Said } }
            }
            if ($yes) { $out = Test-SshLanLogin $Alias }
        }
        if (-not $out.Ok) {
            $w = Get-SshLanLinkWhy 'out' $out.Fault
            Save-SshLanLink $Alias @{ Ip = $Ip; Out = $out.Fault; In = ''; Said = $out.Said }
            Write-Host " [!] ยังเข้าไม่ได้ — $($w.Why)"
            Write-Host "     แก้: $($w.Fix)"
            if ($out.Said) { Write-Host "     ssh บอกว่า: $($out.Said)" }
            # nothing answers: look at the way there (router, Wi-Fi kept apart, asleep)
            if ($out.Fault -in 'timeout', 'route', 'refused') { Write-Host 'ตรวจเส้นทางทีละชั้น:'; Test-SshLanReach $Ip $User $Alias }
            return
        }
        Write-Host " [✓] เข้าได้จริงด้วยกุญแจ: ssh $Alias"
        Write-Host "2. ขากลับ ($Alias → เครื่องนี้)"
        if (-not $Os) { $Os = Get-SshLanPeerOs $Ip }
        $b = Test-SshLanBack $Alias $Os
        if ($b -and $b.Ok) { [void](Write-SshLanBackResult $Alias $Ip $b); return }
        if (-not $b) { [void](Write-SshLanBackResult $Alias $Ip $b); return }
        # this PC takes no SSH at all: that is the reason, whatever the other machine saw (a firewall answers a closed port with silence)
        $here = Get-SshLanInboundFacts $Ip
        if ($here.Service -ne 'Running') { Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = $b.Fault; Name = $b.Name }; foreach ($x in @(Get-SshLanInboundWhy $here)) { Write-Host " [!] $x" }; return }
        $w = Get-SshLanLinkWhy 'in' $b.Fault
        Write-Host " [!] $($w.Why)"
        # it was let in before and only has an old address or an old identity of this PC: put right over there, nothing changes here
        if ($b.Fault -in 'moved', 'hostkey', 'name') { $b = Test-SshLanBack $Alias $Os -Set; if ($b -and $b.Ok) { [void](Write-SshLanBackResult $Alias $Ip $b); return } }
        # keys of an administrator's account and the firewall can only be changed with administrator rights
        if (-not (Test-SshLanAdmin) -and ((Get-SshLanAdminKeyFile).IsAdminUser -or -not $here.Covers)) {
            Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = $b.Fault; Name = $b.Name }
            $global:SshLanNeedAdmin = $true
            Write-Host '     ซ่อมขากลับต้องใช้สิทธิ์ผู้ดูแลของ Windows เปิดโปรแกรมแบบผู้ดูแลแล้วกดอีกครั้ง'
            return
        }
        if (-not (& $Ask "ให้เครื่อง $Alias ($Ip) เข้าเครื่องนี้ด้วย SSH ได้ด้วยไหม`n`nโปรแกรมจะเพิ่มกุญแจของเครื่องนั้น เปิดไฟร์วอลล์ให้เฉพาะที่อยู่นั้น และตั้งชื่อเรียกของเครื่องนี้ไว้ที่เครื่องนั้น")) {
            Save-SshLanLink $Alias @{ Ip = $Ip; Out = 'ok'; In = $b.Fault; Name = $b.Name }
            Write-Host '     ไม่ได้เปลี่ยนอะไร'
            return
        }
        [void](Enable-SshLanBack $Alias $Ip $Os)
    } finally { Set-SshLanProbing '' }
}

# the test button: can others come in here, and does every paired machine really connect, there and back
function Test-SshLanEverything {
    $bad = 0
    Write-Host "เครื่องนี้ ($env:COMPUTERNAME):"
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { Write-Host '  เครื่องนี้ยังไม่ได้ติดตั้งตัวรับ SSH: เข้าไปหาเครื่องอื่นได้ แต่เครื่องอื่นเข้ามาไม่ได้ (ถ้าต้องการ กด "ติดตั้งและเปิดรับ SSH")' }
    else {
        $in = Get-SshLanInboundFacts
        $why = @(Get-SshLanInboundWhy $in)
        foreach ($x in $why) { Write-Host " [!] $x" }
        $bad += @($why | Where-Object { $_ -notmatch 'มีไฟร์วอลล์ของตัวเอง' }).Count
        if ($in.Service -eq 'Running') {
            foreach ($wide in @(Get-SshLanOpenSshRules)) { Write-Host " [!] ไฟร์วอลล์: ยังมีกฎ '$($wide.Name)' ที่ให้ทุกที่อยู่เข้าพอร์ต 22 (กด 'เปิดรับ SSH' อีกครั้งเพื่อปิดกฎนั้น)"; $bad++ }
            $from = "$(Get-SshLanRuleFrom sshd-lan)"
            if ($in.RuleOn) { Write-Host " [✓] เปิดรับ SSH อยู่ ไฟร์วอลล์ให้เข้าจาก: $from" }
            # this PC's own key through its own front door: the service and its settings work (the firewall is not on that way)
            # (only where that key was let in: a PC that joined by a link lets in the inviting PC, not itself, and that is no fault)
            $me = Get-SshLanPrimaryLanIp; $key = Get-SshLanOwnKey
            $blob = (Get-SshLanOwnKeyLine).Split(' ')[1]; $file = (Get-SshLanAdminKeyFile).Path; $mine = $false
            try { $mine = [bool]@([IO.File]::ReadAllLines($file) | Where-Object { $_ -notmatch '^\s*#' -and $_.Contains($blob) }).Count } catch { }
            if ($me -and $mine) {
                $own = Test-SshLanLogin "$(Get-SshLanLoginName)@$me" @('-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', $key)
                if ($own.Ok) { Write-Host " [✓] ตัวรับ SSH ของเครื่องนี้ล็อกอินด้วยกุญแจได้จริง (ลองจากเครื่องนี้เอง)" }
                else { Write-Host " [!] ตัวรับ SSH ของเครื่องนี้ไม่ให้ล็อกอินด้วยกุญแจ — กด 'เปิดรับ SSH' อีกครั้ง $($own.Said)"; $bad++ }
            }
        }
    }
    $paired = @((Get-SshLanPairedHosts).Values | Where-Object { $_.Ours -and ((Test-SshLanPrivateIp $_.HostName) -or (Test-SshLanTailscaleAddress $_.HostName)) } | Sort-Object Alias)
    if (-not $paired.Count) { Write-Host 'ยังไม่มีเครื่องที่จับคู่ไว้ กด "เชื่อมเครื่องอื่น" เพื่อเริ่ม'; return }
    $good = 0; $dim = 0
    $known = Read-SshLanLinks
    foreach ($p in $paired) {
        Write-Host "$($p.Alias) ($($p.HostName)):"
        if (-not @(Select-SshLanMayKnock @($p.HostName)).Count) { Write-Host '  อยู่ในช่วงที่ตั้งไว้ว่าห้ามแตะ จึงไม่ได้ลอง'; continue }
        # asked of the machine itself: the scan may not have run yet
        try { $l = Test-SshLanLink $p $p.HostName (Get-SshLanPeerOs $p.HostName) $known[$p.Alias] } catch { Write-Host " [!] ทดสอบไม่สำเร็จ: $($_.Exception.Message)"; $bad++; continue }
        $s = Get-SshLanLinkState $l
        if ($l.Out -eq 'ok') { Write-Host " [✓] ขาไป: ลองเข้าจริงแล้ว ใช้ได้ (ssh $($p.Alias))"; $good++ }
        switch ($l.In) {
            'ok' { Write-Host " [✓] ขากลับ: ลองเข้าจริงแล้ว ใช้ได้ (ที่เครื่องนั้นพิมพ์ ssh $($l.Name))" }
            'none' { Write-Host '  ขากลับ: ยังไม่ได้ตั้งให้เครื่องนั้นเข้ามา' }
            '' { if ($l.Out -eq 'ok') { Write-Host '  ขากลับ: เครื่องนั้นไม่ส่งผลกลับมา จึงยังไม่รู้ว่าเข้ามาได้ไหม'; $dim++ } }
        }
        if ($s.State -in 'fail', 'half') {
            $bad++
            Write-Host " [!] $(if ($s.State -eq 'fail') { 'ขาไป' } else { 'ขากลับ' }): เข้าไม่ได้ — $($s.Why)"
            Write-Host "     แก้: $($s.Fix)"
            if ($l.Said) { Write-Host "     ssh บอกว่า: $($l.Said)" }
        }
    }
    if ($bad) { Write-Host " [!] สรุป: เข้าได้จริง $good จาก $($paired.Count) เครื่อง มี $bad จุดต้องแก้ (บรรทัด [!] ด้านบน)" }
    elseif ($dim) { Write-Host " สรุป: เครื่องนี้เข้าได้จริง $good เครื่อง แต่ยังไม่รู้ผลขากลับ $dim เครื่อง" }
    else { Write-Host " [✓] สรุป: เข้าได้จริงครบทั้ง $good เครื่อง" }
}
