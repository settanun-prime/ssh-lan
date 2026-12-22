# SSH LAN — one script, menu TUI or CLI. Run on the Windows machine that ACCEPTS ssh (server).
#Requires -Version 5.1
param(
    [ValidateSet('', 'help', 'status', 'harden', 'add-client', 'remove', 'client', 'pair', 'scan', 'discoverable', 'wake', 'run', 'diagnose', 'invite', 'audit')]
    [string]$Action = '',
    [string]$LoginUser = $env:USERNAME,
    [string]$Subnet = '',
    [string]$MyPubKeyPath = '',
    [string]$MyPubKey = '',
    [string]$Target = '',
    [string]$AsUser = '',
    [string]$Alias = '',
    [string]$Range = '',
    [string]$Mac = '',
    [string]$Command = '',
    [int]$Minutes = 15,
    [string]$Usb = '',
    [switch]$Tailscale,
    [switch]$KeyOnly,
    [switch]$Both,
    [switch]$UninstallServer
)
$ErrorActionPreference = 'Stop'
# the app has no console to switch, and starting chcp costs time in every background thread
if (-not $env:SSH_LAN_UI) { try { chcp 65001 > $null } catch {} }
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()
    $OutputEncoding = [Console]::OutputEncoding
} catch {}

. (Join-Path $PSScriptRoot '..\ssh-lan-common.ps1')
$script:SshLanCfg = Get-SshLanSettings

# --- core ---
# by number, not by name: the group is called something else on a Windows in another language
function Test-SshLanAdmin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

function Invoke-SshLanElevate {
    Write-Host 'This action needs Administrator.' -ForegroundColor Yellow
    $r = Read-Host 'Relaunch elevated? [Y/n]'
    if ($r -match '^[nN]') { throw 'Cancelled.' }
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -ArgumentList $arg
    exit 0
}

function Assert-SshLanAdmin {
    if (Test-SshLanAdmin) { return }
    # the window has no console to ask in: it offers the way there itself before it starts the work
    if ($env:SSH_LAN_UI) { throw 'ต้องเปิดโปรแกรมแบบผู้ดูแลก่อน (ปุ่ม "เปิดใหม่แบบผู้ดูแล")' }
    Invoke-SshLanElevate
}

$script:SshLanNoServer = 'เครื่องนี้ยังไม่มี OpenSSH Server ติดตั้งที่ การตั้งค่า > ระบบ > ฟีเจอร์เสริม > ดูฟีเจอร์ > OpenSSH Server แล้วลองอีกครั้ง'

# is this account an administrator (whether or not it runs as one now)? sshd reads the keys of those from another file.
# Asked of the account itself: listing the group fails on a PC that has a deleted account left in it
# every change to who may come in is a firewall rule: with the service off Windows only says so in a long English error
function Assert-SshLanFirewallService {
    $svc = Get-Service mpssvc -ErrorAction SilentlyContinue
    if (-not $svc -or "$($svc.Status)" -ne 'Running') { throw 'บริการไฟร์วอลล์ของ Windows (Windows Defender Firewall) หยุดอยู่ จึงตั้งไม่ได้ว่าใครเข้าได้ เปิดบริการนี้ที่ services.msc แล้วลองอีกครั้ง' }
}

function Test-SshLanAdminUser([string]$User) {
    $sid = 'S-1-5-32-544'
    if ($User -eq $env:USERNAME) { return [bool]@([Security.Principal.WindowsIdentity]::GetCurrent().Claims | Where-Object { $_.Value -eq $sid }).Count }
    try {
        $name = (([Security.Principal.SecurityIdentifier]$sid).Translate([Security.Principal.NTAccount]).Value -split '\\')[-1]
        foreach ($m in @(([ADSI]"WinNT://./$name,group").Invoke('Members'))) { if ("$($m.GetType().InvokeMember('Name', 'GetProperty', $null, $m, $null))" -eq $User) { return $true } }
    } catch { }
    return $false
}

# whose desktop this is: an administrator's window can belong to another account than the person sitting here. '' = not known
function Get-SshLanDesktopUser {
    try {
        $s = [Diagnostics.Process]::GetCurrentProcess().SessionId
        $p = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$s" -ErrorAction Stop)[0]
        if ($p) { return [string](Invoke-CimMethod -InputObject $p -MethodName GetOwner -ErrorAction Stop).User }
    } catch { }
    return ''
}

function Get-SshLanProfileDir([string]$User) {
    if ($User -eq $env:USERNAME) { return $env:USERPROFILE }
    try {
        $id = (New-Object Security.Principal.NTAccount $User).Translate([Security.Principal.SecurityIdentifier]).Value
        $dir = [string](Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$id" -ErrorAction Stop).ProfileImagePath
        if ($dir) { return [Environment]::ExpandEnvironmentVariables($dir) }
    } catch { }
    return "C:\Users\$User"
}

function Get-SshLanAdminKeyFile {
    param([string]$User = $env:USERNAME)
    $isAdmin = Test-SshLanAdminUser $User
    $path = if ($isAdmin) { "$env:ProgramData\ssh\administrators_authorized_keys" } else { Join-Path (Get-SshLanProfileDir $User) '.ssh\authorized_keys' }
    return @{ Path = $path; IsAdminUser = $isAdmin }
}

function Resolve-SshLanPublicKey {
    param([string]$Path = '', [string]$Line = '', [string]$User = $env:USERNAME)
    if ($Line) {
        $Line = $Line.Trim()
    } else {
        if (-not $Path) { throw 'ยังไม่ได้ให้กุญแจสาธารณะ' }
        if (-not (Test-Path -LiteralPath $Path)) { throw "ไม่พบไฟล์: $Path" }
        $Line = (Get-Content -LiteralPath $Path | Where-Object { $_ -match '\S' } | Select-Object -First 1)
    }
    $Line = $Line.Trim().Trim([char]0xFEFF)
    if ($Line -notmatch '^(ssh-(ed25519|rsa|ecdsa)|ecdsa-sha2-)') { throw 'กุญแจสาธารณะผิดรูปแบบ (ต้องขึ้นต้นด้วย ssh-ed25519, ssh-rsa หรือ ecdsa-sha2-)' }
    return $Line
}

function Add-SshLanKeyLine {
    param([string]$Path, [string]$Key)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    # a line that was switched off with # lets nobody in: only a live one counts as "there already"
    if ((Test-Path -LiteralPath $Path) -and @(Select-String -LiteralPath $Path -SimpleMatch $Key | Where-Object { $_.Line -notmatch '^\s*#' }).Count) { return $false }
    # a file someone edited by hand may end without a line break: two keys on one line let nobody in
    $was = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) } else { '' }
    if ($was -and -not $was.EndsWith("`n")) { $Key = "`r`n$Key" }
    Add-Content -LiteralPath $Path -Value $Key -Encoding ascii
    return $true
}

function Set-SshLanKeyAcl { param([string]$Path)
    # the server also turns the file down when some other account owns it
    if (Test-Path -LiteralPath $Path) { icacls $Path /setowner '*S-1-5-32-544' | Out-Null; icacls $Path /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null }
}

function Set-SshLanSshdConfig {
    param([hashtable]$Settings)
    $configPath = "$env:ProgramData\ssh\sshd_config"
    # the server writes its settings file the first time it starts: until then the one Windows ships is the starting point
    if (-not (Test-Path -LiteralPath $configPath)) {
        $first = @("$env:SystemRoot\System32\OpenSSH\sshd_config_default", "$env:ProgramFiles\OpenSSH\sshd_config_default") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $first) { throw $script:SshLanNoServer }
        New-Item -ItemType Directory -Force -Path (Split-Path $configPath) | Out-Null
        Copy-Item -LiteralPath $first -Destination $configPath
    }
    $script:SshLanConfigBackup = "$configPath.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item -LiteralPath $configPath -Destination $script:SshLanConfigBackup -Force
    # the newest ten are kept
    Get-ChildItem -LiteralPath (Split-Path $configPath) -Filter 'sshd_config.bak-*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip 10 | Remove-Item -Force -ErrorAction SilentlyContinue
    # UTF-8, which is what sshd reads: an account name can hold Thai letters
    $lines = @([IO.File]::ReadAllLines($configPath, (New-Object Text.UTF8Encoding $false)))
    # sshd reads everything after a Match line as part of that Match, and Windows ships the file with
    # "Match Group administrators" at the end: a setting added below it does not hold for other users.
    $first = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*Match\s') { $first = $i; break } }
    $head = New-Object System.Collections.Generic.List[string]
    $tail = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $first; $i++) { $head.Add($lines[$i]) }
    # earlier versions of this app wrote their lines there, unindented: take those out again. Other Match blocks are not ours
    $inAdmins = $false
    for ($i = $first; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*Match\s') { $inAdmins = $lines[$i] -match '^\s*Match\s+Group\s+administrators\s*$' }
        elseif ($inAdmins -and $lines[$i] -match '^([A-Za-z]+)\s' -and $Settings.ContainsKey($Matches[1])) { continue }
        $tail.Add($lines[$i])
    }
    foreach ($key in $Settings.Keys) {
        $name = [regex]::Escape($key)
        $repl = "$key $($Settings[$key])"
        # a line in use first, then the commented example, else a new line above the first Match
        $idx = $head.FindIndex([Predicate[string]] { param($l) $l -match "^\s*$name\s+" })
        if ($idx -lt 0) { $idx = $head.FindIndex([Predicate[string]] { param($l) $l -match "^\s*#\s*$name\s+" }) }
        if ($idx -ge 0) { $head[$idx] = $repl; continue }
        $at = $head.Count
        while ($at -gt 0 -and -not $head[$at - 1].Trim()) { $at-- }
        $head.Insert($at, $repl)
    }
    [IO.File]::WriteAllLines($configPath, [string[]]@($head.ToArray() + $tail.ToArray()), (New-Object Text.UTF8Encoding $false))
}

function Test-SshLanSshdConfig {
    $exe = @("$env:ProgramFiles\OpenSSH\sshd.exe", "$env:SystemRoot\System32\OpenSSH\sshd.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $exe) { return }
    # sshd explains a bad config on stderr; under Stop, PowerShell 5.1 turns that line into a terminating
    # NativeCommandError before the exit code is ever read, so the 'open for SSH' button failed with the wrong error
    $out = @(Invoke-SshLanNative $exe @('-t') 20000 -WithError)
    if ($global:SshLanNativeExit -ne 0) {
        $msg = ($out -join "`n").Trim()
        throw $(if ($msg) { $msg } else { "sshd -t ล้มเหลว (รหัส $global:SshLanNativeExit)" })
    }
}

# how sshd wants an account in AllowUsers: small letters, "?" for a space (a space would start the next name) and for the "\" behind a domain
function Get-SshLanAllowUser([string]$User) {
    if ($User -eq $env:USERNAME) { $User = Get-SshLanLoginName }
    return ($User.ToLowerInvariant() -replace '[\s\\]', '?')
}

# rules that let ANYBODY reach the SSH port, other than this app's own: OpenSSH from winget or GitHub, or a guide from the web, leaves one
# behind under another name, and Windows adds such rules up, so ours alone would limit nothing. Read through COM: every rule in one call
function Get-SshLanOpenSshRules {
    foreach ($r in (New-Object -ComObject HNetCfg.FwPolicy2).Rules) {
        if (-not $r.Enabled -or $r.Direction -ne 1 -or $r.Action -ne 1 -or $r.Protocol -notin 6, 256 -or "$($r.RemoteAddresses)" -ne '*') { continue }
        if ("$($r.Name)" -match '^(OpenSSH LAN$|sshlan-)') { continue }
        if ("$($r.LocalPorts)" -eq '22' -or "$($r.ApplicationName)" -match '(?i)\\sshd\.exe$') { $r }
    }
}

# sshlan-keep-22 is made when the firewall is switched on and lets the whole LAN in: once a range is chosen here, only that range counts
function Disable-SshLanOpenSshRules {
    Get-NetFirewallRule -Name sshlan-keep-22 -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    Get-NetFirewallRule -Name '*OpenSSH-Server*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $open = try { @(Get-SshLanOpenSshRules) } catch { @() }
    foreach ($r in $open) {
        $name = [string]$r.Name
        try { $r.Enabled = $false; Write-Host "  ปิดกฎเดิมที่ให้ทุกคนเข้าพอร์ต 22: $name" }
        catch { Write-Host " [!] ยังมีกฎไฟร์วอลล์ที่ให้ทุกคนเข้าพอร์ต 22 และปิดให้ไม่ได้: $name (อาจตั้งมาจากองค์กร)" }
    }
}

function Test-SshLanFirewallOn {
    $fw = New-Object -ComObject HNetCfg.FwPolicy2
    foreach ($bit in 1, 2, 4) { if (($fw.CurrentProfileTypes -band $bit) -and -not $fw.FirewallEnabled($bit)) { return $false } }
    return $true
}

# another machine's key goes in here, and the answer to "can it come in now?" is what is really so: a key is no use while SSH is off
# here or the firewall keeps that address out
function Add-SshLanPeerHere([string]$PubKey, [string]$Ip) {
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { Write-Host ' [!] เครื่องนี้ยังไม่ได้ติดตั้ง OpenSSH Server เครื่องนั้นจึงยังเข้ามาไม่ได้ (ติดตั้งแล้วกดจับคู่อีกครั้ง)'; return $false }
    $info = Get-SshLanAdminKeyFile -User $env:USERNAME
    if ($info.IsAdminUser -and -not (Test-SshLanAdmin)) { Write-Host ' [!] เปิดโปรแกรมแบบผู้ดูแล แล้วจับคู่อีกครั้ง เพื่อให้เครื่องนั้นเข้ามาที่เครื่องนี้ได้'; return $false }
    [void](Add-SshLanKeyLine -Path $info.Path -Key $PubKey)
    if ($info.IsAdminUser) { Set-SshLanKeyAcl -Path $info.Path }
    if ("$((Get-Service sshd).Status)" -ne 'Running') { Write-Host ' [!] เพิ่มกุญแจของเครื่องนั้นแล้ว แต่เครื่องนี้ปิดรับ SSH อยู่ กด "เปิดรับ SSH" ก่อน เครื่องนั้นจึงจะเข้ามาได้'; return $false }
    if ($Ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { try { $Ip = @([Net.Dns]::GetHostAddresses($Ip) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0].IPAddressToString } catch { } }
    $in = $false
    try {
        $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if ($rule -and "$($rule.Enabled)" -eq 'True') {
            # only an address on this LAN or Tailscale is let in: pairing with a server on the internet opens nothing to the internet
            $near = (Test-SshLanPrivateIp $Ip) -or (Test-SshLanTailscaleAddress $Ip)
            $new = Get-SshLanAllowAfterAdd @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" }) $Ip
            if ($new -and $near -and (Test-SshLanAdmin)) { Set-NetFirewallRule -Name sshd-lan -RemoteAddress $new; Write-Host "  ไฟร์วอลล์: เพิ่ม $Ip ให้เข้าได้แล้ว"; $new = $null }
            $in = -not $new
        }
        if (-not $in) { $in = -not (Test-SshLanFirewallOn) -or [bool]@(Get-SshLanOpenSshRules).Count }
    } catch { }
    if (-not $in) { Write-Host " [!] เพิ่มกุญแจของเครื่องนั้นแล้ว แต่ไฟร์วอลล์ของเครื่องนี้ยังไม่ให้ $Ip เข้า กด `"เปิดรับ SSH`" โดยเลือกวงที่มีเครื่องนั้น" }
    return $in
}

function Restart-SshLanSshd { Test-SshLanSshdConfig; Restart-Service sshd }

function Show-SshLanFingerprint { param([string]$Pub)
    $t = Join-Path $env:TEMP 'ssh-lan-fp.pub'
    Set-Content -LiteralPath $t -Value $Pub -Encoding ascii
    & ssh-keygen -lf $t | Out-Host
    Remove-Item -LiteralPath $t -Force
}

function Read-SshLanPubKeyInteractive {
    Write-Host '  ใช้กุญแจที่มีอยู่บนเครื่องนี้ ไม่ต้องวางไฟล์' -ForegroundColor Cyan
    Show-SshLanFill -Label 'หากุญแจ'
    return Get-SshLanAutoPublicKey
}

# --- actions ---
function Get-SshLanStatus {
    Assert-SshLanAdmin
    $svc = Get-Service sshd -ErrorAction SilentlyContinue
    Write-Host "`n--- Status ---" -ForegroundColor Cyan
    Write-Host "Computer: $env:COMPUTERNAME  User: $LoginUser"
    if ($svc) { Write-Host "sshd: $($svc.Status) ($($svc.StartType))" } else { Write-Host 'sshd: not installed' }
    $addr = Get-SshLanRuleFrom sshd-lan
    Write-Host $(if ($null -ne $addr) { "Firewall: TCP 22 from $addr" } else { 'Firewall: no sshd-lan rule' })
    $listen = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq 22 }).Count
    Write-Host "Port 22 listen: $(if ($listen) { 'yes' } else { 'no' })"
    $info = Get-SshLanAdminKeyFile -User $LoginUser
    Write-Host "Key file: $($info.Path)"
    if (Test-Path -LiteralPath $info.Path) {
        $lines = @(Get-Content -LiteralPath $info.Path -Encoding ascii | Where-Object { $_ -match '\S' })
        Write-Host "Keys: $($lines.Count)"
        foreach ($l in $lines) { Show-SshLanFingerprint -Pub $l.Trim() }
    }
    $ip = @(Get-SshLanNet NetIPAddress | Where-Object { Test-SshLanPrivateIp $_.IPAddress } | ForEach-Object { $_.IPAddress }) -join ', '
    Write-Host "LAN IP: $ip"
}

function Invoke-SshLanAddClient {
    param([string]$Path = '', [string]$Line = '')
    Assert-SshLanAdmin
    $pub = if ($Path -or $Line) { Resolve-SshLanPublicKey -Path $Path -Line $Line } else { Read-SshLanPubKeyInteractive }
    $kf = (Get-SshLanAdminKeyFile -User $LoginUser).Path
    $added = Add-SshLanKeyLine -Path $kf -Key $pub
    Set-SshLanKeyAcl -Path $kf
    Restart-SshLanSshd
    Write-Host $(if ($added) { '  เพิ่มกุญแจแล้ว' } else { '  กุญแจนี้อยู่แล้ว ไม่ต้องทำซ้ำ' }) -ForegroundColor Green
    Show-SshLanFingerprint -Pub $pub
}

# opening again with another choice: what was let in one by one, and Tailscale, stays when a whole range is chosen. Another range, or
# everything when one single machine is chosen, does not: that is what choosing means, and it is said
function Get-SshLanAllowOnReopen([string[]]$Was, [string]$Chosen) {
    $kept = @(); $left = @()
    $range = $Chosen -match '/(?!32$)\d+$'
    foreach ($a in @($Was | Where-Object { $_ })) {
        $one = $a -replace '/(32|255\.255\.255\.255)$', ''
        $single = $one -match '^\d{1,3}(\.\d{1,3}){3}$'
        if ($single -and (Test-SshLanIpInCidr $one $Chosen)) { continue }
        if (-not $single -and (ConvertTo-SshLanCidrText $a) -eq $Chosen) { continue }
        if ($a -eq 'LocalSubnet' -and $Chosen -eq (Get-SshLanLocalCidr)) { continue }
        if ($range -and $single) { $kept += "$one/32" }
        elseif ($range -and $a -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') { $kept += $a }
        else { $left += $(if ($a -eq 'LocalSubnet') { 'ทุกวงที่เครื่องนี้ต่ออยู่' } else { $a }) }
    }
    return @{ Kept = $kept; Left = $left }
}

# Windows hands a range back with a long mask: 192.0.2.0/255.255.255.0 is 192.0.2.0/24
function ConvertTo-SshLanCidrText([string]$Range) {
    if ($Range -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,3}(?:\.\d{1,3}){3})$') { return $Range }
    $net = $Matches[1]; $bits = 0
    foreach ($o in $Matches[2] -split '\.') { $bits += ([Convert]::ToString([int]$o, 2) -replace '0', '').Length }
    return "$net/$bits"
}

# an address, a range or the word for this PC's own networks, in a form the firewall takes
function Test-SshLanRangeText([string]$Range) {
    if ($Range -eq 'LocalSubnet') { return $true }
    $p = (ConvertTo-SshLanCidrText $Range) -split '/'; $ip = $null
    return [bool]($p.Count -le 2 -and $p[0] -match '^\d{1,3}(\.\d{1,3}){3}$' -and [Net.IPAddress]::TryParse($p[0], [ref]$ip) -and ($p.Count -eq 1 -or ($p[1] -match '^\d{1,2}$' -and [int]$p[1] -le 32)))
}

# the firewall list after letting $Ip in; $null when it is already covered (nothing to change)
function Get-SshLanAllowAfterAdd([string[]]$Existing, [string]$Ip) {
    $cur = @($Existing | Where-Object { $_ } | ForEach-Object { "$_" })
    if ($cur -contains 'Any') { return $null }
    # the word a joined machine's rule has: every network this PC is on
    if ($cur -contains 'LocalSubnet' -and (Test-SshLanIpInCidr $Ip (Get-SshLanLocalCidr))) { return $null }
    foreach ($c in $cur) { if (Test-SshLanIpInCidr $Ip $c) { return $null } }
    return @($cur + "$Ip/32")
}

# the other PC's key, plus its address through this PC's firewall (that one address, nothing wider);
# the first time this also turns SSH on
function Invoke-SshLanAddPeer {
    param([string]$Line, [string]$Ip = '', [string[]]$ExtraIp = @())
    Assert-SshLanAdmin
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { throw $script:SshLanNoServer }
    # the other PC's addresses, its LAN address first; each is let in on its own, nothing wider
    $all = @(@($Ip) + @($ExtraIp) | Where-Object { $_ } | Select-Object -Unique)
    $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
    if ($Ip -and -not $rule) {
        # first time: set SSH up for the LAN address. Only the LAN address does this: a peer that sent nothing but a
        # Tailscale address gets its key added and nothing else is switched on or off (as before)
        Invoke-SshLanHarden -SubnetIn "$Ip/32" -Line $Line
        $all = @($all | Where-Object { $_ -ne $Ip })
    } else {
        Invoke-SshLanAddClient -Line $Line
    }
    foreach ($one in $all) {
        $rule = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if (-not $rule) { break }
        $cur = @(($rule | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" })
        $new = Get-SshLanAllowAfterAdd $cur $one
        if ($new) {
            Set-NetFirewallRule -Name sshd-lan -RemoteAddress $new
            Write-Host "  ไฟร์วอลล์: เพิ่ม $one ให้เข้าได้แล้ว"
        } else {
            Write-Host "  ไฟร์วอลล์: $one อยู่ในที่อนุญาตอยู่แล้ว"
        }
    }
}

# the SSH server that belongs to Windows, fetched by Windows itself. Nothing to do when it is there
function Install-SshLanServer {
    if (Get-Service sshd -ErrorAction SilentlyContinue) { return }
    Assert-SshLanAdmin
    Write-Host 'กำลังติดตั้ง OpenSSH Server จาก Windows (ดาวน์โหลดจาก Windows Update ใช้เวลาไม่กี่นาที)...'
    $said = ''
    try { $r = Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop } catch { $said = "$($_.Exception.Message) $('0x{0:X8}' -f $_.Exception.HResult)" }
    if (Get-Service sshd -ErrorAction SilentlyContinue) {
        # Windows opens port 22 to every address when it installs the server: not before the person has chosen who may come in
        Disable-SshLanOpenSshRules
        Write-Host ' [✓] ติดตั้ง OpenSSH Server แล้ว'
        return
    }
    throw (Get-SshLanInstallWhy $said ([bool]($r -and $r.RestartNeeded)))
}

function Get-SshLanInstallWhy([string]$Said, [bool]$Restart) {
    if ($Restart) { return 'ติดตั้ง OpenSSH Server แล้ว แต่ Windows ต้องรีสตาร์ทก่อนจึงจะใช้ได้ รีสตาร์ทแล้วกด "เปิดรับ SSH" อีกครั้ง' }
    if ($Said -match '(?i)0x800f0954|0x8024500c|0x80240438') { return 'ติดตั้งไม่ได้: Windows ของเครื่องนี้รับอัปเดตจากเซิร์ฟเวอร์ของบริษัท ซึ่งไม่มี OpenSSH Server ให้ ให้ผู้ดูแลระบบติดตั้ง หรือใช้ตัวติดตั้งจากหน้า Win32-OpenSSH บน GitHub' }
    if ($Said -match '(?i)0x8024402c|0x80072ee7|0x80072efd|0x80072ee2|0x80240437|0x8024401c') { return 'ติดตั้งไม่ได้: ต่อ Windows Update ไม่ติด ตรวจอินเทอร์เน็ตของเครื่องนี้ แล้วกดอีกครั้ง' }
    return "ติดตั้ง OpenSSH Server ไม่สำเร็จ $Said — ลองที่ การตั้งค่า > ระบบ > ฟีเจอร์เสริม > ดูฟีเจอร์ > OpenSSH Server แล้วกดอีกครั้ง".Replace('  ', ' ')
}

function Invoke-SshLanHarden {
    param([string]$SubnetIn, [string]$Path = '', [string]$Line = '')
    if (-not $SubnetIn) { throw 'ยังไม่ได้เลือกวง IP ที่อนุญาต เช่น 192.0.2.0/24' }
    # checked before anything is taken away: a range Windows refuses would leave no rule at all, and every paired machine outside
    if (-not (Test-SshLanRangeText $SubnetIn)) { throw "วง IP ไม่ถูกต้อง: $SubnetIn" }
    Assert-SshLanAdmin
    Assert-SshLanFirewallService
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { throw $script:SshLanNoServer }
    if (-not $Path -and -not $Line) {
        $def = "$env:USERPROFILE\.ssh\$($script:SshLanCfg.identityFile).pub"
        if (Test-Path -LiteralPath $def) { $Path = $def }
    }
    if (-not $Path -and -not $Line) {
        $pub = Read-SshLanPubKeyInteractive
    } else {
        $pub = Resolve-SshLanPublicKey -Path $Path -Line $Line
    }
    $info = Get-SshLanAdminKeyFile -User $LoginUser
    $dir = Split-Path -Parent $info.Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    # add, never replace: pressing this again must not drop the keys other machines were given in the connect window
    [void](Add-SshLanKeyLine -Path $info.Path -Key $pub)
    if ($info.IsAdminUser) { Set-SshLanKeyAcl -Path $info.Path }
    Disable-SshLanOpenSshRules
    # machines let in one by one (a pairing, a Tailscale address) stay let in when a whole range is opened: opening again must not lock
    # them out. Choosing one single machine does mean only that one, and then it is said who is left out
    $kept = @(); $left = @()
    try {
        $old = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        $was = @(if ($old -and "$($old.Enabled)" -eq 'True') { ($old | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" } })
        $sort = Get-SshLanAllowOnReopen $was $SubnetIn
        $kept = @($sort.Kept); $left = @($sort.Left)
    } catch { }
    Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -Name sshd-lan -DisplayName 'OpenSSH LAN' -Protocol TCP -LocalPort 22 -Action Allow -RemoteAddress (@($SubnetIn) + $kept) -Profile Any | Out-Null
    if ($kept.Count) { Write-Host "  ที่อนุญาตไว้นอกวงนี้ยังเข้าได้เหมือนเดิม: $($kept -join ', ')" }
    if ($left.Count) { Write-Host " [!] ที่เคยอนุญาตไว้แต่ไม่อยู่ในตัวเลือกนี้ จะเข้าไม่ได้แล้ว: $($left -join ', ')" }
    # a server that has never run has no identity keys yet, and refuses every settings file until it has: it makes them at its first start
    $first = $false
    if (-not @(Get-ChildItem -Path "$env:ProgramData\ssh\ssh_host_*_key" -ErrorAction SilentlyContinue).Count) {
        Write-Host '  เปิดบริการ SSH ครั้งแรก (สร้างกุญแจประจำเครื่อง)'
        $first = $true
        Set-Service sshd -StartupType Automatic; Start-Service sshd
        for ($i = 0; $i -lt 20 -and -not @(Get-ChildItem -Path "$env:ProgramData\ssh\ssh_host_*_key" -ErrorAction SilentlyContinue).Count; $i++) { Start-Sleep -Milliseconds 250 }
    }
    # settings the server will not start with are not left behind: the file goes back to what it was
    $script:SshLanConfigBackup = ''
    try {
        Set-SshLanSshdConfig -Settings @{
            PasswordAuthentication = 'no'; PubkeyAuthentication = 'yes'; KbdInteractiveAuthentication = 'no'
            AuthenticationMethods = 'publickey'; PermitEmptyPasswords = 'no'; MaxAuthTries = '3'; AllowUsers = (Get-SshLanAllowUser $LoginUser)
        }
        Test-SshLanSshdConfig
    } catch {
        $why = $_.Exception.Message
        # one that ran for the first time just now runs on Windows' own settings, which take passwords: it does not stay on
        if ($first) { Stop-Service sshd -Force -ErrorAction SilentlyContinue; Set-Service sshd -StartupType Manual -ErrorAction SilentlyContinue }
        if (-not $script:SshLanConfigBackup -or -not (Test-Path -LiteralPath $script:SshLanConfigBackup)) { throw }
        Copy-Item -LiteralPath $script:SshLanConfigBackup -Destination "$env:ProgramData\ssh\sshd_config" -Force
        throw "OpenSSH ไม่รับการตั้งค่าใหม่ จึงคืนไฟล์ sshd_config เป็นของเดิม: $why"
    }
    Set-Service sshd -StartupType Automatic
    # Automatic alone leaves a Disabled/Stopped service down after "ปิดการรับ"; start so the ready message is true.
    # a server that was already running keeps its old rules (passwords allowed) until it is restarted
    if ("$((Get-Service sshd).Status)" -eq 'Running') { Restart-Service sshd -Force } else { Start-Service sshd }
    if ($env:SSH_LAN_UI) {
        Write-Host "เปิดรับ SSH สำเร็จ (อนุญาตเครือข่าย: $SubnetIn)"
        Write-Host "บริการ OpenSSH Server (sshd) เริ่มทำงานและพร้อมรับการเชื่อมต่อแล้ว"
    } else {
        Write-Host "`nHarden OK. Firewall: $SubnetIn" -ForegroundColor Green
        Show-SshLanFingerprint -Pub $pub
        Write-Host 'Add more clients with menu [2] Add client key.'
    }
}

function Invoke-SshLanRemove {
    param([switch]$Uninstall)
    Assert-SshLanAdmin
    if ($Uninstall -and $PSVersionTable.PSEdition -eq 'Core') {
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Action remove -UninstallServer
        exit $LASTEXITCODE
    }
    # same any-address rules Harden strips; Windows can recreate OpenSSH-Server-* after an update
    Get-NetFirewallRule -Name '*OpenSSH-Server*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    foreach ($n in 'sshd-lan', 'sshlan-keep-22') { Get-NetFirewallRule -Name $n -ErrorAction SilentlyContinue | Remove-NetFirewallRule }
    Get-NetFirewallRule -Name 'sshlan-temp-22-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $n = $_.Name
        Remove-NetFirewallRule -Name $n -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName "SSH LAN expire $n" -Confirm:$false -ErrorAction SilentlyContinue
    }
    if (Get-Service sshd -ErrorAction SilentlyContinue) {
        Stop-Service sshd -Force -ErrorAction SilentlyContinue
        Set-Service sshd -StartupType Disabled
    }
    if ($Uninstall) { Remove-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null }
    $listen = @(Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction SilentlyContinue)
    if ($env:SSH_LAN_UI) {
        Write-Host "ปิดการรับ SSH บนเครื่องนี้เรียบร้อย"
        if ($listen.Count) {
            Write-Host " [!] พอร์ต 22 ยัง Listen อยู่ ($($listen.Count) socket) — ตรวจว่ามีโปรแกรมอื่นเปิด SSH หรือยัง"
        } else {
            Write-Host " [✓] พอร์ต 22 ไม่รับการเชื่อมต่อแล้ว"
        }
        Write-Host "แผนผังอาจยังมีจุดวิ่ง: ทราฟฟิกการ์ดเน็ต / session SSH ขาออก / Tailscale — ไม่ได้แปลว่าเครื่องนี้ยังรับ SSH"
        $amber = 0
        try {
            $audit = Get-SshLanLatestAudit
            $me = Get-SshLanPrimaryLanIp
            if ($audit -and $me) {
                $m = @($audit.Machines | Where-Object { [string]$_.Ip -eq $me })[0]
                if ($m) { $amber = [int]$m.Amber }
            }
        } catch { }
        if ($amber -gt 0) {
            Write-Host "จุดเหลืองบนแผนผัง = ผล audit ($amber รายการควรตรวจ) ไม่เกี่ยวกับปุ่มปิด SSH · ปิดทีละพอร์ตได้ที่ปุ่มตรวจความปลอดภัย"
        }
    } else {
        Write-Host 'Remove OK.' -ForegroundColor Green
        if ($listen.Count) { Write-Host "WARN: port 22 still listening ($($listen.Count))" -ForegroundColor Yellow }
    }
}

function Show-SshLanMotion {
    param([string]$Label, [int]$Ms = 700)
    if ($env:SSH_LAN_UI) { if ($Label) { Write-Host "  $Label" }; return }
    $spin = @('|', '/', '-', '\')
    $n = [Math]::Max(6, [int]($Ms / 70))
    for ($i = 0; $i -lt $n; $i++) {
        $dot = ('.' * (($i % 3) + 1)).PadRight(3)
        Write-Host -NoNewline ("`r  {0}  {1} {2}   " -f $spin[$i % 4], $Label, $dot) -ForegroundColor Magenta
        Start-Sleep -Milliseconds 70
    }
    Write-Host ''
}

function Show-SshLanFill {
    param([string]$Label)
    if ($env:SSH_LAN_UI) { Write-Host "  $Label"; return }
    $width = 22
    for ($i = 0; $i -le $width; $i++) {
        $bar = ('#' * $i).PadRight($width)
        $color = if ($i -lt $width) { 'Cyan' } else { 'Green' }
        Write-Host -NoNewline ("`r  [{0}] {1}   " -f $bar, $Label) -ForegroundColor $color
        Start-Sleep -Milliseconds 28
    }
    Write-Host ''
}

function Show-SshLanBoot {
    if ($env:SSH_LAN_UI) { return }
    Clear-Host
    $logo = @(
        '  .  SSH',
        '  .. SSH ใน',
        '  ... SSH ในบ้าน'
    )
    foreach ($line in $logo) {
        Write-Host $line -ForegroundColor Cyan
        Start-Sleep -Milliseconds 120
    }
    Show-SshLanFill -Label 'เตรียมเมนู'
}

function Show-SshLanSteps {
    param([string]$Title, [int]$Now, [string[]]$Labels)
    if ($env:SSH_LAN_UI) { Write-Host "  $Title ($Now/$($Labels.Count))"; return }
    Clear-Host
    Write-Host ''
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host ''
    for ($i = 0; $i -lt $Labels.Count; $i++) {
        $n = $i + 1
        $on = $n -eq $Now
        $done = $n -lt $Now
        $color = if ($on) { 'Green' } elseif ($done) { 'DarkGreen' } else { 'DarkGray' }
        $mark = if ($done) { 'ok' } elseif ($on) { '>>' } else { '  ' }
        Write-Host ("  {0}  {1}  {2}" -f $mark, $n, $Labels[$i]) -ForegroundColor $color
        if ($i -lt $Labels.Count - 1) {
            Write-Host '       |' -ForegroundColor DarkGray
        }
    }
    Write-Host ''
}

# /32 picks in the allow-list: never this PC, the router, or network/broadcast
function Test-SshLanAllowListHost([string]$Ip, [string[]]$Self, [string[]]$Gateways) {
    if (-not $Ip -or -not (Test-SshLanPrivateIp $Ip)) { return $false }
    if ($Ip -match '\.(0|255)$') { return $false }
    if (@($Self) -contains $Ip) { return $false }
    if (@($Gateways) -contains $Ip) { return $false }
    return $true
}

function Get-SshLanIpChoices {
    $choices = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    function Add-Choice([string]$Cidr, [string]$Note) {
        if (-not $Cidr) { return }
        $norm = ConvertTo-SshLanCidrText $Cidr   # the firewall hands a range back with its mask written out
        # the firewall hands a single host back without a mask: same entry as the "/32" one from ARP
        if ($norm -match '^\d{1,3}(\.\d{1,3}){3}$') { $norm += '/32' }
        if ($norm -match '\.255(/32)?$') { return }
        if ($seen.ContainsKey($norm)) { return }
        $seen[$norm] = $true
        $choices.Add([pscustomobject]@{ Cidr = $norm; Note = $Note })
    }
    $local = @(Get-SshLanNet NetIPAddress | Where-Object { Test-SshLanPrivateIp $_.IPAddress })
    $self = @($local | ForEach-Object { [string]$_.IPAddress })
    $gateways = @(Get-SshLanNet NetRoute "DestinationPrefix = '0.0.0.0/0'" |
        ForEach-Object { [string]$_.NextHop } | Where-Object { $_ -and $_ -ne '0.0.0.0' } | Select-Object -Unique)
    # the real LAN card first (the one the dropdown picks); VirtualBox/VMware/WSL ranges are not the home network
    $primary = Get-SshLanPrimaryLanIp
    foreach ($a in @($local | Sort-Object { [string]$_.IPAddress -ne $primary })) {
        if ([string]$a.IPAddress -match '^169\.254\.') { continue }
        $note = if ([string]$a.IPAddress -eq $primary) { 'ทั้งวง LAN · แนะนำ' } else { "วงของการ์ด $($a.InterfaceAlias) · ไม่ใช่วงบ้าน" }
        Add-Choice (ConvertTo-SshLanCidr $a.IPAddress $a.PrefixLength) $note
    }
    $now = Get-SshLanRuleFrom sshd-lan   # into a variable: @(...) around the call would keep several addresses together as one
    foreach ($c in $now) { Add-Choice ([string]$c) 'ที่เปิดไว้อยู่ตอนนี้' }
    Get-SshLanNeighbors |
        Where-Object { $_.State -in 'Reachable', 'Stale', 'Permanent' -and (Test-SshLanAllowListHost ([string]$_.IPAddress) $self $gateways) } |
        ForEach-Object { Add-Choice "$($_.IPAddress)/32" 'เครื่องในเครือข่าย' }
    # scan store fills gaps ARP forgot; without this the allow dropdown looks empty after a cold start
    $knownPath = Get-SshLanKnownDevicesPath
    if (Test-Path -LiteralPath $knownPath) {
        try {
            foreach ($d in ConvertFrom-SshLanJsonList (Get-Content -LiteralPath $knownPath -Raw -Encoding UTF8)) {
                $ip = [string]$d.Ip
                if (-not (Test-SshLanAllowListHost $ip $self $gateways)) { continue }
                if (-not (Test-SshLanRecentlySeen ([string]$d.LastSeen))) { continue }
                Add-Choice "$ip/32" 'เคยสแกนเจอ'
            }
        } catch { }
    }
    try {
        # this app probes port 22 of its own PC often: read far enough back that real logins are not pushed out
        $log = @(Get-WinEvent -LogName 'OpenSSH/Operational' -MaxEvents 200 -ErrorAction SilentlyContinue | ForEach-Object { $_.Message })
        foreach ($ip in Get-SshLanLoginSources $log $self) {
            if (-not (Test-SshLanAllowListHost $ip $self $gateways)) { continue }
            Add-Choice "$ip/32" 'เครื่องที่เคยเชื่อมต่อ'
        }
    } catch { }
    return $choices
}

# addresses that really tried to log in (accepted or failed), newest first; this PC's own addresses and loopback left out
function Get-SshLanLoginSources([string[]]$Messages, [string[]]$Self) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($m in $Messages) {
        if ("$m" -notmatch '(Accepted|Failed) \S+ for \S+ from (\d+\.\d+\.\d+\.\d+)') { continue }
        $ip = $Matches[2]
        if ($ip -match '^127\.' -or @($Self) -contains $ip -or $out.Contains($ip)) { continue }
        $out.Add($ip)
    }
    return $out.ToArray()
}

function Select-SshLanSubnet {
    $choices = @(Get-SshLanIpChoices)
    Write-Host '  เลือกหมายเลขของเครื่องที่จะเข้ามา' -ForegroundColor Yellow
    Write-Host ''
    $i = 1
    foreach ($c in $choices) {
        $note = switch -Regex ($c.Note) {
            'whole LAN' { 'ทั้งวงในบ้าน' }
            'current firewall' { 'ที่เปิดไว้อยู่ตอนนี้' }
            'neighbor' { 'เจอในเครือข่าย' }
            'recent SSH' { 'เคยเข้ามาแล้ว' }
            default { $c.Note }
        }
        Write-Host ("  [{0}] " -f $i) -NoNewline -ForegroundColor Green
        Write-Host $c.Cidr -NoNewline -ForegroundColor White
        Write-Host "   $note" -ForegroundColor DarkGray
        $i++
    }
    Write-Host '  [0] ' -NoNewline -ForegroundColor Green
    Write-Host 'พิมพ์ IP เอง' -ForegroundColor White
    Write-Host ''
    $pick = Read-Host '  หมายเลข'
    if ($pick -eq '0') {
        $manual = Read-Host '  IP เช่น 192.0.2.50'
        if ($manual -match '^\d+\.\d+\.\d+\.\d+$') { return "$manual/32" }
        if ($manual -match '^\d+\.\d+\.\d+\.\d+/\d+$') { return $manual }
        throw 'รูปแบบ IP ไม่ถูก'
    }
    $n = 0
    if (-not [int]::TryParse($pick, [ref]$n) -or $n -lt 1 -or $n -gt $choices.Count) { throw 'เลือกหมายเลขในรายการ' }
    return $choices[$n - 1].Cidr
}

function Get-SshLanAutoPublicKey {
    $dir = Join-Path $env:USERPROFILE '.ssh'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    # this PC's own key only, made by this app. Never the Git/cloud key (id_ed25519) or whichever .pub comes first:
    # that key belongs to other services, and handing it to other machines would tie them all to it
    $found = Join-Path $dir "$($script:SshLanCfg.identityFile).pub"
    if (-not (Test-Path -LiteralPath $found)) { $found = $null }
    $made = $false
    if (-not $found) {
        $priv = Join-Path $dir $script:SshLanCfg.identityFile
        Show-SshLanMotion -Label 'กำลังสร้างกุญแจ' -Ms 600
        $madeKey = New-SshLanKey $priv "$env:USERNAME@$env:COMPUTERNAME-ssh-lan"
        if (-not $madeKey) { throw 'สร้างกุญแจไม่สำเร็จ' }
        $found = "$priv.pub"
        $made = $true
    }
    $line = (Resolve-SshLanPublicKey -Path $found)
    Write-Host $(if ($made) { '  สร้างกุญแจใหม่ให้เครื่องนี้แล้ว' } else { '  ใช้กุญแจของเครื่องนี้ที่โปรแกรมสร้างไว้' }) -ForegroundColor Green
    Write-Host "  $found" -ForegroundColor DarkGray
    Show-SshLanFingerprint -Pub $line
    return $line
}

function Start-SshLanEnable {
    $steps = @('เลือก IP ที่เข้าได้', 'เตรียมกุญแจให้', 'เปิดใช้')
    Show-SshLanSteps -Title 'เปิดใช้' -Now 1 -Labels $steps
    $sn = Select-SshLanSubnet
    Show-SshLanMotion -Label "เลือก $sn"
    Show-SshLanSteps -Title 'เปิดใช้' -Now 2 -Labels $steps
    $pub = Get-SshLanAutoPublicKey
    Show-SshLanMotion -Label 'ตรวจกุญแจ'
    Show-SshLanSteps -Title 'เปิดใช้' -Now 3 -Labels $steps
    Show-SshLanMotion -Label 'กำลังเปิดใช้' -Ms 900
    Invoke-SshLanHarden -SubnetIn $sn -Line $pub
    $ip = Get-SshLanPrimaryLanIp
    Write-Host ''
    Write-Host '  เสร็จแล้ว ไม่ต้องกดเมนู 2' -ForegroundColor Green
    if ($ip) {
        Write-Host "  IP เครื่องนี้ตอนนี้: $ip (DHCP เปลี่ยนได้ — client รันเมนู [1] จะหา IP ให้)" -ForegroundColor Cyan
    }
    Write-Host "  จากเครื่องที่จะเข้า: ssh-lan.ps1 เมนู [1] หรือ  ssh $($script:SshLanCfg.hostAlias) hostname" -ForegroundColor Yellow
    Write-Host "  ssh $($script:SshLanCfg.hostAlias) hostname" -ForegroundColor White
    Write-Host ''
}

function Start-SshLanDisable {
    $steps = @('ดูว่าจะปิดอะไร', 'ยืนยัน', 'ปิด')
    Show-SshLanSteps -Title 'ถอน' -Now 1 -Labels $steps
    Write-Host '  [1] ปิดรับเข้า ยังเก็บโปรแกรมไว้' -ForegroundColor Yellow
    Write-Host '  [2] ปิดรับเข้า และถอนโปรแกรม SSH Server' -ForegroundColor Red
    Write-Host '  [0] กลับ' -ForegroundColor DarkGray
    Write-Host ''
    $mode = Read-Host '  หมายเลข'
    if ($mode -eq '0') { return }
    if ($mode -ne '1' -and $mode -ne '2') { throw 'เลือก 1 หรือ 2' }
    Show-SshLanSteps -Title 'ถอน' -Now 2 -Labels $steps
    Write-Host '  พิมพ์ YES เพื่อยืนยัน' -ForegroundColor Yellow
    $y = Read-Host '  '
    if ($y -ne 'YES') { Write-Host '  ยกเลิก' -ForegroundColor DarkGray; return }
    Show-SshLanSteps -Title 'ถอน' -Now 3 -Labels $steps
    Show-SshLanMotion -Label 'กำลังปิด' -Ms 900
    if ($mode -eq '2') { Invoke-SshLanRemove -Uninstall } else { Invoke-SshLanRemove }
    Write-Host ''
    Write-Host '  ปิดแล้ว เครื่องนี้ไม่รับ SSH จากวง LAN' -ForegroundColor Green
    Write-Host ''
}

# open / refused (something answered no: service off, or that machine's firewall rejects this PC) / timeout (nothing answered).
# Windows retries a refused connection for about 2 s before it reports it, so wait at least 3 s
function Get-SshLanPortState([string]$Ip, [int]$Port, [int]$Ms = 3000) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $t = $client.ConnectAsync($Ip, $Port)
        try { $done = $t.Wait($Ms) } catch { $done = $true }
        if (-not $done) { return 'timeout' }
        if (-not $t.IsFaulted -and $client.Connected) { return 'open' }
        $se = $t.Exception.InnerException -as [System.Net.Sockets.SocketException]
        if ($se -and $se.SocketErrorCode -eq 'ConnectionRefused') { return 'refused' }
        return 'timeout'
    } finally { $client.Close() }
}

# 'static' when the address was set by hand, 'dhcp' when the router handed it out, $null when this PC does not have it
function Get-SshLanIpMode([string]$Ip) {
    if ($Ip -notmatch '^[\d.]+$') { return $null }
    $a = @(Get-SshLanNet NetIPAddress "AddressFamily = 2 AND IPAddress = '$Ip'")[0]
    if (-not $a) { return $null }
    if ([int]$a.PrefixOrigin -eq 1) { return 'static' }
    return 'dhcp'
}

function Test-SshLanPort([string]$Ip, [int]$Port = 22, [int]$Ms = 500) {
    $client = New-Object System.Net.Sockets.TcpClient
    try { return ($client.ConnectAsync($Ip, $Port).Wait($Ms) -and $client.Connected) } catch { return $false } finally { $client.Close() }
}

# addresses outside the ranges marked safe (production lines): only those may be knocked on
function Select-SshLanMayKnock([string[]]$Ips) { return @(Get-SshLanScanPlan $Ips (Get-SshLanRangesConfig) | Where-Object { $_.probePorts } | ForEach-Object { $_.ip }) }

# every address in the local /24 that answers on port 22 (shortcut: /24 only, even on a wider network)
function Find-SshLanSshHosts {
    $jobs = New-Object System.Collections.Generic.List[object]
    $own = @(Get-SshLanNet NetIPAddress | Where-Object { Test-SshLanPrivateIp $_.IPAddress } | ForEach-Object { $_.IPAddress })
    # only the home network: VirtualBox/VMware ranges would add ~750 connects and fake hits
    $lanIp = Get-SshLanPrimaryLanIp
    foreach ($mine in @($lanIp | Where-Object { $_ })) {
        $base = ($mine -split '\.')[0..2] -join '.'
        foreach ($ip in @(Select-SshLanMayKnock @(1..254 | ForEach-Object { "$base.$_" }))) {
            if ($own -contains $ip) { continue }
            $client = New-Object System.Net.Sockets.TcpClient
            $jobs.Add([pscustomobject]@{ Ip = $ip; Client = $client; Task = $client.ConnectAsync($ip, 22) })
        }
    }
    Start-Sleep -Milliseconds 900
    $open = @($jobs | Where-Object { $_.Task.IsCompleted -and -not $_.Task.IsFaulted -and $_.Client.Connected } | ForEach-Object { $_.Ip })
    foreach ($j in $jobs) { $j.Client.Close() }
    return $open
}

function Find-SshLanServerIp {
    $cfg = $script:SshLanCfg
    $known = New-Object System.Collections.Generic.List[string]
    if ($env:SSH_SERVER_IP) { $known.Add($env:SSH_SERVER_IP) }
    $conf = Join-Path $env:USERPROFILE '.ssh\config'
    if (Test-Path -LiteralPath $conf) {
        $q = [regex]::Escape($cfg.hostAlias)
        # (?=\s|$): "ssh-lan-nas" is another machine
        $block = [regex]::Match([IO.File]::ReadAllText($conf), "(?ms)^Host\s+$q(?=\s|$).*?(?=^Host\s|^Match\s|\z)")
        $m = [regex]::Match($block.Value, '(?m)^\s*HostName\s+(\S+)')
        if ($m.Success) { $known.Add($m.Groups[1].Value) }
    }
    foreach ($ip in @($cfg.serverIpSearch)) { if ($ip) { $known.Add([string]$ip) } }
    if ($cfg.serverHost) { $known.Add([string]$cfg.serverHost) }
    foreach ($target in ($known | Select-Object -Unique)) {
        if (-not (Test-SshLanPort $target)) { continue }
        try {
            $a = [System.Net.Dns]::GetHostAddresses($target) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
            if ($a) { return $a.IPAddressToString }
        } catch { }
        return $target
    }

    # nothing known answered: look at the whole local network and keep the host our key opens
    $found = @(Find-SshLanSshHosts)
    if ($found.Count -le 1) { return ($found | Select-Object -First 1) }
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $key = Join-Path $env:USERPROFILE ".ssh\$($cfg.identityFile)"
    if ((Test-Path -LiteralPath $ssh) -and (Test-Path -LiteralPath $key)) {
        foreach ($ip in $found) {
            [void](Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=3', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', $key, "$($cfg.serverUser)@$ip", 'exit'))
            if ($global:SshLanNativeExit -eq 0) { return $ip }
        }
    }
    return $found[0]
}

function Test-SshLanIsServer {
    [bool](Get-Service sshd -ErrorAction SilentlyContinue)
}

function Backup-SshLanFile([string]$Path) {
    if (Test-Path -LiteralPath $Path) {
        Copy-Item -LiteralPath $Path -Destination ($Path + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
        # the newest ten are kept: an address that moves every day must not fill the folder
        Get-ChildItem -LiteralPath (Split-Path -Parent $Path) -Filter ((Split-Path -Leaf $Path) + '.bak-*') -File -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -Skip 10 | Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

function Set-EditorPlatform([string]$Path) {
    $alias = $script:SshLanCfg.hostAlias
    $q = [regex]::Escape($alias)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding $true
    if (-not (Test-Path -LiteralPath $Path)) {
        $text = "{`r`n  `"remote.SSH.remotePlatform`": {`r`n    `"$alias`": `"windows`"`r`n  }`r`n}`r`n"
        [System.IO.File]::WriteAllText($Path, $text, $enc)
        return 'สร้างใหม่'
    }
    Backup-SshLanFile $Path
    $text = [System.IO.File]::ReadAllText($Path)
    $text2 = [regex]::Replace($text, "(`"$q`"\s*:\s*)`"(linux|mac|windows)`"", '${1}"windows"')
    if ($text2 -notmatch "`"$q`"\s*:\s*`"windows`"") {
        if ($text2 -match '"remote\.SSH\.remotePlatform"\s*:\s*\{') {
            $text2 = [regex]::Replace($text2, '("remote\.SSH\.remotePlatform"\s*:\s*\{)', "`$1`r`n    `"$alias`": `"windows`",", 1)
        } else {
            $idx = $text2.LastIndexOf('}')
            if ($idx -lt 0) { throw "ไฟล์ตั้งค่าไม่ใช่ JSON: $Path" }
            $head = $text2.Substring(0, $idx).TrimEnd()
            $comma = ''
            if ($head -match '[^\s\{\[]$') { $comma = ',' }
            $text2 = $head + "$comma`r`n  `"remote.SSH.remotePlatform`": { `"$alias`": `"windows`" }`r`n" + $text2.Substring($idx)
        }
    }
    [System.IO.File]::WriteAllText($Path, $text2, $enc)
    if ($text2 -eq $text) { return 'ตั้งไว้แล้ว' }
    return 'แก้แล้ว'
}

function Set-ClientSshConfig {
    $cfgData = $script:SshLanCfg
    $alias = $cfgData.hostAlias
    $q = [regex]::Escape($alias)
    $dir = Join-Path $env:USERPROFILE '.ssh'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $cfg = Join-Path $dir 'config'
    $serverIp = Find-SshLanServerIp
    if (-not $serverIp) { throw 'ไม่พบเซิร์ฟเวอร์ที่เปิดพอร์ต 22 ในวง LAN — เปิดเครื่องรับ SSH ก่อน หรือใส่ IP ใน serverIpSearch ของ config.json' }
    $block = @"
Host $alias $serverIp
  HostName $serverIp
  User $($cfgData.serverUser)
  IdentityFile ~/.ssh/$($cfgData.identityFile)
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
"@
    if (-not (Test-Path -LiteralPath $cfg)) {
        [System.IO.File]::WriteAllText($cfg, $block + "`r`n")
        return "สร้างใหม่ (HostName $serverIp)"
    }
    $text = [System.IO.File]::ReadAllText($cfg)
    # only our own entry is edited: from its Host line to the next Host or Match. The static [regex]::Replace has no
    # "how many" argument (a number there means options), which is how every other machine's address got overwritten
    $m = [regex]::Match($text, "(?ms)^Host\s+$q(?=\s|$).*?(?=^Host\s|^Match\s|\z)")
    if ($m.Success) {
        Backup-SshLanFile $cfg
        $mine = ([regex]'^[^\r\n]*').Replace($m.Value, "Host $alias $serverIp", 1)
        $mine = ([regex]'(?m)^(\s*HostName\s+)\d+\.\d+\.\d+\.\d+').Replace($mine, "`${1}$serverIp", 1)
        [System.IO.File]::WriteAllText($cfg, $text.Substring(0, $m.Index) + $mine + $text.Substring($m.Index + $m.Length))
        return "อัปเดต IP → $serverIp"
    }
    Backup-SshLanFile $cfg
    [System.IO.File]::AppendAllText($cfg, "`r`n" + $block + "`r`n")
    return "เพิ่มแล้ว (HostName $serverIp)"
}

function Repair-ThisClient {
    $steps = @('ตั้งโปรแกรมให้รู้ว่าเป็น Windows', 'จัดไฟล์ SSH', 'ตรวจกุญแจ', 'ทดสอบเชื่อมต่อ')
    Show-SshLanSteps -Title 'จัดการเครื่องนี้' -Now 1 -Labels $steps
    Show-SshLanFill -Label 'VS Code / Cursor'
    foreach ($pair in @(
            @{ Name = 'VS Code'; Path = (Join-Path $env:APPDATA 'Code\User\settings.json') },
            @{ Name = 'Cursor'; Path = (Join-Path $env:APPDATA 'Cursor\User\settings.json') }
        )) {
        if ($pair.Name -eq 'Cursor' -and -not (Test-Path -LiteralPath (Split-Path $pair.Path))) { continue }
        $r = Set-EditorPlatform $pair.Path
        Write-Host "  $($pair.Name): $r" -ForegroundColor Green
    }
    Show-SshLanSteps -Title 'จัดการเครื่องนี้' -Now 2 -Labels $steps
    Show-SshLanFill -Label 'ไฟล์ SSH'
    Write-Host "  $(Set-ClientSshConfig)" -ForegroundColor Green
    Show-SshLanSteps -Title 'จัดการเครื่องนี้' -Now 3 -Labels $steps
    Show-SshLanFill -Label 'กุญแจ'
    $key = Join-Path $env:USERPROFILE ".ssh\$($script:SshLanCfg.identityFile)"
    $pub = "$key.pub"
    if ((Test-Path -LiteralPath $key) -and (Test-Path -LiteralPath $pub)) {
        # Write-Host, not Out-Host: the app's log only gets what goes through the output streams
        ssh-keygen -lf $pub | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host '  ยังไม่มีคู่กุญแจ' -ForegroundColor Yellow
        if ($env:SSH_LAN_UI) { $y = 'Y' } else { $y = Read-Host '  สร้างคู่ใหม่ให้เลยไหม [Y/n]' }
        if ($y -notmatch '^[nN]') {
            New-Item -ItemType Directory -Force -Path (Split-Path $key) | Out-Null
            Show-SshLanMotion -Label 'สร้างกุญแจ' -Ms 500
            if (-not (New-SshLanKey $key "$env:USERNAME@$env:COMPUTERNAME")) { throw 'สร้างกุญแจไม่สำเร็จ' }
            Write-Host '  นำบรรทัดนี้ไปเพิ่มบนเครื่องรับ SSH (ปุ่ม เชื่อมเครื่องอื่น > ไม่ใช้รหัสผ่าน)' -ForegroundColor Yellow
            Get-Content -LiteralPath $pub | ForEach-Object { Write-Host $_ }
        }
    }
    Show-SshLanSteps -Title 'จัดการเครื่องนี้' -Now 4 -Labels $steps
    Show-SshLanFill -Label 'เชื่อมต่อ'
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $ok = $false
    if (Test-Path $ssh) {
        # stderr is the reason when it fails; under Stop, PowerShell 5.1 would turn it into an error of its own
        $said = @(Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', $script:SshLanCfg.hostAlias, 'hostname') 15000 -WithError)
        $ok = $global:SshLanNativeExit -eq 0
        foreach ($l in $said) { Write-Host "  $l" }
    }
    Write-Host ''
    if (-not $ok) { Write-Host " [!] ตั้งค่าเครื่องนี้แล้ว แต่ยังเข้า $($script:SshLanCfg.hostAlias) ไม่ได้: ที่เครื่องรับ SSH กด 'เชื่อมเครื่องอื่น' > 'ไม่ใช้รหัสผ่าน' แล้ววางกุญแจของเครื่องนี้" -ForegroundColor Yellow; Write-Host ''; return }
    Write-Host "  เสร็จ ปิด VS Code แล้วเปิดใหม่ แล้วเชื่อม $($script:SshLanCfg.hostAlias)" -ForegroundColor Green
    Write-Host ''
}

# --- pairing: put this machine's key on another machine (Windows, Linux or macOS) ---
# Every machine keeps its own key pair. Only public keys travel; no private key is ever copied.

# Windows PowerShell 5.1 drops an empty argument, so the empty passphrase goes through a raw argument string
function New-SshLanKey([string]$Path, [string]$Comment) {
    $Comment = $Comment -replace '[^A-Za-z0-9@._-]', '-'
    $p = Start-Process -FilePath ssh-keygen -ArgumentList "-q -t ed25519 -N `"`" -f `"$Path`" -C `"$Comment`"" -NoNewWindow -Wait -PassThru
    return ($p.ExitCode -eq 0 -and (Test-Path -LiteralPath "$Path.pub"))
}

function Get-SshLanOwnKey {
    $dir = Join-Path $env:USERPROFILE '.ssh'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $key = Join-Path $dir $script:SshLanCfg.identityFile
    if (-not (Test-Path -LiteralPath "$key.pub")) {
        if (-not (New-SshLanKey $key "$env:USERNAME@$env:COMPUTERNAME-ssh-lan")) { throw 'สร้างกุญแจไม่สำเร็จ' }
    }
    return $key
}

# a public key line with a label of plain letters: the label is only a note, but an account name in it (spaces, Thai, DOMAIN\name) made the
# whole key look wrong. Also puts right the keys made before
function ConvertTo-SshLanKeyLine([string]$Line) {
    $type, $blob, $label = "$Line".Trim() -split '\s+', 3
    if (-not $blob) { return "$Line".Trim() }
    $label = "$label" -replace '[^A-Za-z0-9@._-]', '-'
    return "$type $blob$(if ($label) { " $label" })"
}
# this PC's own public key, ready to send (the pair is made the first time)
function Get-SshLanOwnKeyLine { return (ConvertTo-SshLanKeyLine (Get-Content -LiteralPath "$(Get-SshLanOwnKey).pub" -TotalCount 1)) }

# a public key line is data, but it ends up inside a command on another machine: only known-safe characters pass
# what this PC sends: its public key, and who/where it is so the other side can let it in and ssh back
function New-SshLanKeyBundle([string]$KeyLine) {
    $ip = Get-SshLanPrimaryLanIp
    $bits = @()
    # written like in a web address, so a space in it does not end it; plain names look as they always did
    $user = Get-SshLanLoginName
    if (Test-SshLanUserName $user) { $bits += "user=$([Uri]::EscapeDataString($user))" }
    if ($env:COMPUTERNAME -match '^[A-Za-z0-9-]{1,63}$') { $bits += "host=$env:COMPUTERNAME" }
    if ($ip) { $bits += "ip=$ip" }
    # the Tailscale address too, when Tailscale is connected: the way round a network that keeps the machines apart
    $ts = Get-SshLanOwnTailscaleIp
    if ($ts) { $bits += "ts=$ts" }
    if (-not $bits) { return $KeyLine }
    return "$KeyLine`n# sshlan $($bits -join ' ')"
}

function Test-SshLanPublicKeyLine([string]$Line) {
    return [bool]($Line -match '^(ssh-(ed25519|rsa)|ecdsa-sha2-nistp\d{3}) [A-Za-z0-9+/=]+( [A-Za-z0-9@._-]+)?$')
}

function ConvertTo-SshLanEncodedCommand([string]$Script) {
    return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
}

# ssh in a window of its own: the target's password is typed there, this program never sees it
function Invoke-SshLanSshWindow([string[]]$SshArgs) {
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $quoted = ($SshArgs | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ' '
    $enc = ConvertTo-SshLanEncodedCommand "& '$ssh' $quoted; exit `$LASTEXITCODE"
    $p = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList '-NoProfile', '-EncodedCommand', $enc -PassThru
    # wait without freezing the window when the app is the caller (Update-Ui exists only there)
    while (-not $p.HasExited) {
        if (Get-Command Update-Ui -CommandType Function -ErrorAction SilentlyContinue) { Update-Ui }
        Start-Sleep -Milliseconds 150
    }
    $p.WaitForExit()
    return $p.ExitCode
}

# one machine's own block in an ssh config: from its Host line to the next Host or Match (or the end). $null when it has none
function Find-SshLanHostBlock([string]$Text, [string]$Alias) {
    # (?=\s|$) so "Host prime" never matches "Host prime-2": a name that starts the same is another machine
    $rx = '(?ms)^[ \t]*(?i:Host)[ \t]+{0}(?=\s|$).*?(?=^[ \t]*(?i:Host|Match)\s|\z)' -f [regex]::Escape($Alias)
    $m = [regex]::Match($Text, $rx)
    if ($m.Success) { return $m }
}

# was this Host block written by this app (its key, or its note)? One without either is the person's own: never changed
function Test-SshLanOwnHostBlock([string]$Block) {
    return [bool]($Block -match "(?im)^\s*IdentityFile\s+\S*$([regex]::Escape($script:SshLanCfg.identityFile))[ \t]*\r?$" -or $Block -match '(?im)^\s*#\s*ssh-lan\b')
}

# the name `ssh <alias>` for a paired machine in ~/.ssh/config. Written again when it is there already: only the lines this app
# writes are changed, what the person added to that block (ProxyJump, ForwardAgent...) and every other block stay as they are
function Add-SshLanHostEntry([string]$Alias, [string]$HostName, [string]$User, [string]$Key, [string]$Mac = '', [string]$HostKey = '', [string]$Name = '') {
    $cfg = Join-Path $env:USERPROFILE '.ssh\config'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cfg) | Out-Null
    $text = if (Test-Path -LiteralPath $cfg) { [IO.File]::ReadAllText($cfg) } else { '' }
    if ($text) { Backup-SshLanFile $cfg }
    $who = if ($User -match '\s') { '"' + $User + '"' } else { $User }   # a name with a space goes in quotes
    $ours = @("  HostName $HostName", "  User $who", "  IdentityFile ~/.ssh/$(Split-Path -Leaf $Key)", '  IdentitiesOnly yes', '  StrictHostKeyChecking accept-new')
    $meta = Format-SshLanHostMeta $Mac $HostKey $Name
    if ($meta) { $ours += "  $meta" }
    $was = Find-SshLanHostBlock $text $Alias
    if ($was) {
        $lines = @($was.Value.TrimEnd() -split '\r?\n')
        # a port of an earlier pairing goes too: this one was made on port 22
        $kept = @($lines | Select-Object -Skip 1 | Where-Object { $_.Trim() -and $_ -notmatch '^\s*(HostName|User|Port|IdentityFile|IdentitiesOnly|StrictHostKeyChecking)\b' -and $_ -notmatch '^\s*#\s*ssh-lan\b' })
        $block = (@($lines[0]) + $ours + $kept) -join "`r`n"
        $after = $text.Substring($was.Index + $was.Length)
        $new = $text.Substring(0, $was.Index) + $block + "`r`n" + $(if ($after) { "`r`n" } else { '' }) + $after
    } else {
        $block = (@("Host $Alias") + $ours) -join "`r`n"
        $new = Add-SshLanHostBlock $text $block
    }
    [IO.File]::WriteAllText($cfg, $new)
}

# ssh takes the first value it reads: a new name goes in front of the first line that is about every machine (Host *, Match), or that
# line's user and key would win. Without one it goes at the end
function Add-SshLanHostBlock([string]$Text, [string]$Block) {
    $all = [regex]::Match($Text, '(?im)^[ \t]*(Host[ \t][^\r\n]*[*?]|Match[ \t])')
    if (-not $all.Success) { return $Text.TrimEnd() + $(if ($Text.Trim()) { "`r`n`r`n" } else { '' }) + $Block + "`r`n" }
    return $Text.Substring(0, $all.Index) + $Block + "`r`n`r`n" + $Text.Substring($all.Index)
}

# two machines can carry the same name (every new PC is a DESKTOP-something, every Raspberry a raspberrypi). The name of one that is
# paired already is never pointed at another: the second one gets its address behind the name. The same machine at a new address,
# proven by its host key, keeps its name
function Get-SshLanFreeAlias([string]$Alias, [string]$Ip, [string]$HostKey) {
    $cfg = Join-Path $env:USERPROFILE '.ssh\config'
    $text = if (Test-Path -LiteralPath $cfg) { [IO.File]::ReadAllText($cfg) } else { '' }
    $try = $Alias
    for ($i = 0; $i -lt 20; $i++) {
        $m = Find-SshLanHostBlock $text $try
        # (a name can also stand further along on someone's Host line: "Host nas vm")
        if (-not $m -and $text -notmatch "(?im)^[ \t]*Host[ \t]+\S+[ \t]+(?:\S+[ \t]+)*$([regex]::Escape($try))(?=\s|$)") { return $try }
        if (-not $m) { $try = "$Alias-$($i + 2)"; continue }
        $was = [regex]::Match($m.Value, '(?im)^\s*HostName\s+(\S+)').Groups[1].Value
        # a name the person made for something of their own is taken, whatever address it has
        $mine = Test-SshLanOwnHostBlock $m.Value
        $pin = (ConvertFrom-SshLanHostMeta $m.Value).HostKey
        $keys = @($(if ($pin) { $pin } elseif ($was) { Get-SshLanKnownHostKeys $was }) | Where-Object { $_ })
        if ($mine -and (-not $was -or $was -eq $Ip -or ($HostKey -and $keys -contains $HostKey))) { return $try }
        $try = "$Alias-" + $(if ($Ip -match '\.(\d+)$' -and -not $i) { $Matches[1] } else { [string]($i + 2) })
    }
    return $try
}

function Show-SshLanFoundHosts {
    Write-Host 'กำลังสแกนหาเครื่องที่เปิดพอร์ต 22 ในวง LAN...'
    $found = @(Find-SshLanSshHosts)
    $script:FoundSshHosts = $found
    if ($found.Count -eq 0) {
        Write-Host ' [!] ไม่พบเครื่องที่เปิดรับ SSH ในวงบ้าน'
        Write-Host '     จับคู่คือเครื่องนี้ต่อไปหาเครื่องนั้น เครื่องนั้นต้องเปิดรับ SSH และอนุญาต IP ของเครื่องนี้ก่อน'
        Write-Host '     ถ้าเครื่องนั้นมีโปรแกรมนี้: ทั้งสองเครื่องกด "เชื่อมเครื่องอื่น" > "ไม่ใช้รหัสผ่าน" ส่งกุญแจให้กัน (วางแล้วกดเพิ่ม โปรแกรมเปิดรับและตั้งชื่อเรียกให้เอง)'
        Write-Host '     ถ้าไม่มี: กด "เชื่อมเครื่องอื่น" > "เครื่องใหม่" เครื่องนั้นเปิดลิงก์เดียวก็ตั้งให้เอง'
        return
    }
    foreach ($ip in $found) { Write-Host "  พบ $ip" }
    Write-Host 'พิมพ์ผู้ใช้@IP ของเครื่องที่ต้องการในช่อง แล้วกดจับคู่'
}

function Invoke-SshLanPair {
    param([string]$Target, [string]$User, [string]$Alias, [switch]$Both, [string]$Mac = '', [string]$Name = '')
    if ($Target -match '^([^@]+)@(.+)$') { $User = $Matches[1]; $Target = $Matches[2] }
    if ($Target -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]*$') { throw 'ชื่อหรือ IP ของเครื่องปลายทางไม่ถูกต้อง' }
    if (-not $User) { $User = $script:SshLanCfg.serverUser }
    if (-not (Test-SshLanUserName $User)) { throw 'ชื่อผู้ใช้ของเครื่องปลายทางไม่ถูกต้อง' }
    if ($Alias -and $Alias -notmatch '^[A-Za-z0-9._-]+$') { throw 'ชื่อเรียก (alias) ใช้ได้เฉพาะ a-z 0-9 . _ -' }
    if (-not (Test-SshLanPort $Target 22 1500)) { throw "เครื่อง $Target ไม่ตอบที่พอร์ต 22 — เปิดรับ SSH บนเครื่องนั้นก่อน" }

    $key = Get-SshLanOwnKey
    $pub = Get-SshLanOwnKeyLine
    if (-not (Test-SshLanPublicKeyLine $pub)) { throw 'รูปแบบ public key ไม่ถูกต้อง' }

    $sys32 = Join-Path $env:SystemRoot 'System32\OpenSSH'
    $ssh = Join-Path $sys32 'ssh.exe'
    # the server's own banner tells Windows (OpenSSH_for_Windows) from Linux and macOS, which take the same commands
    # the version string is what says Windows (OpenSSH_for_Windows), and it can arrive on either stream
    $banner = (@(Invoke-SshLanNative (Join-Path $sys32 'ssh-keyscan.exe') @('-T', '3', $Target) 12000 -WithError) -join "`n")
    $isWindows = $banner -match '(?i)for_windows'
    $os = if ($isWindows) { 'Windows' } else { 'Linux / macOS' }
    Write-Host "เครื่องปลายทาง: $os"

    if ($isWindows) {
        $remote = 'powershell -NoProfile -EncodedCommand ' + (ConvertTo-SshLanEncodedCommand @"
`$ProgressPreference='SilentlyContinue'; `$k='$pub'; `$adm=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
`$f=if(`$adm){Join-Path `$env:ProgramData 'ssh\administrators_authorized_keys'}else{Join-Path `$env:USERPROFILE '.ssh\authorized_keys'}
New-Item -Force -ItemType Directory (Split-Path `$f)|Out-Null
if(-not(Test-Path `$f) -or -not(Select-String -LiteralPath `$f -SimpleMatch -Quiet `$k)){if((Test-Path `$f) -and [IO.File]::ReadAllText(`$f) -match '[^\n]\z'){`$k=[Environment]::NewLine+`$k}; Add-Content -LiteralPath `$f -Value `$k -Encoding ascii}
if(`$adm){icacls `$f /setowner '*S-1-5-32-544'|Out-Null; icacls `$f /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F'|Out-Null}
"@)
    } else {
        $remote = "umask 077; mkdir -p ~/.ssh; chmod 700 ~/.ssh; touch ~/.ssh/authorized_keys; tail -c1 ~/.ssh/authorized_keys | grep -q . && echo >> ~/.ssh/authorized_keys; { grep -qxF '$pub' ~/.ssh/authorized_keys || echo '$pub' >> ~/.ssh/authorized_keys; } && chmod 600 ~/.ssh/authorized_keys"
    }

    # the address may have belonged to another machine, or this one was set up again: ssh would refuse it and look like a wrong password
    if (-not (Confirm-SshLanHostKey $Target "$User@$Target")) { throw "ยังไม่ได้จับคู่ เพราะ $Target ไม่ใช่เครื่องเดิมที่จำไว้ ตรวจที่เครื่องนั้นก่อน" }
    $common = @('-o', 'IdentitiesOnly=yes', '-i', $key)
    # this PC's key may be there already (given by hand, or paired before): then no password is needed, and none may be taken any more
    $code = 0
    $first = Test-SshLanLogin "$User@$Target" ($common + @('-o', 'StrictHostKeyChecking=accept-new'))
    if ($first.Ok) { Write-Host 'เครื่องนั้นรับกุญแจของเครื่องนี้อยู่แล้ว ไม่ต้องใส่รหัสผ่าน' }
    elseif (-not (Test-SshLanPasswordOffered "$User@$Target")) { throw "เครื่อง $Target ปิดการเข้าด้วยรหัสผ่านไว้ (โปรแกรมนี้ปิดให้ตอนกด 'เปิดรับ SSH') จึงจับคู่ด้วยรหัสผ่านไม่ได้ ใช้ 'ไม่ใช้รหัสผ่าน' (ส่งกุญแจให้กัน) หรือ 'เครื่องใหม่' (ลิงก์เชิญ) แทน ต่อกันได้เหมือนกัน" }
    else {
    Write-Host 'ใส่รหัสผ่านของเครื่องปลายทางในหน้าต่างที่เปิดขึ้น (โปรแกรมนี้ไม่เห็นรหัสผ่าน)'
    $code = Invoke-SshLanSshWindow @('-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10', "$User@$Target", $remote)
    if ($code -ne 0) { throw "ใส่กุญแจที่เครื่องปลายทางไม่สำเร็จ (ssh ออกด้วยรหัส $code) — ตรวจชื่อผู้ใช้/รหัสผ่าน และดูว่าเครื่องนั้นยังเปิดให้ล็อกอินด้วยรหัสผ่านอยู่ (ถ้าเครื่องนั้นปิดรหัสผ่านไว้ ให้เลือก 'เครื่องใหม่' หรือ 'ไม่ใช้รหัสผ่าน' แทน)" }
    }

    # prove it: the key alone must open the door now
    $common = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'IdentitiesOnly=yes', '-i', $key, "$User@$Target")
    $name = @(Invoke-SshLanNative $ssh ($common + 'hostname') 12000)
    if ($global:SshLanNativeExit -ne 0) { throw 'ใส่กุญแจแล้ว แต่ยังเข้าด้วยกุญแจไม่ได้ — เครื่องปลายทางอาจไม่ยอมรับ public key' }
    # a name given for it stands, unless the person wrote that name themselves for something of their own
    $conf = Join-Path $env:USERPROFILE '.ssh\config'
    $there = if ($Alias -and (Test-Path -LiteralPath $conf)) { Find-SshLanHostBlock ([IO.File]::ReadAllText($conf)) $Alias }
    $asked = $Alias -and (-not $there -or (Test-SshLanOwnHostBlock $there.Value))
    if (-not $Alias) { $Alias = (("$($name | Select-Object -First 1)").Trim().ToLower() -replace '[^a-z0-9-]', '-').Trim('-') }
    # pin the machine's identity with the name, so a DHCP move can be detected and repaired without asking
    $hostKey = Get-SshLanRemoteHostKey $Target 22
    if (-not $asked) { $Alias = Get-SshLanFreeAlias $(if ($Alias) { $Alias } else { $Target }) $Target $hostKey }
    Add-SshLanHostEntry $Alias $Target $User $key $Mac $hostKey $Name
    # and once more by that name, the way a person will type it: a line of someone's own in ssh config can still stand in the way
    $try = Test-SshLanLogin $Alias
    Save-SshLanLink $Alias @{ Ip = $Target; Out = $(if ($try.Ok) { 'ok' } else { $try.Fault }); In = ''; Said = $try.Said }
    if (-not $try.Ok) { throw "กุญแจเข้า $Target ได้แล้ว แต่ ssh $Alias ยังเข้าไม่ได้: $((Get-SshLanLinkWhy 'out' $try.Fault).Why) $($try.Said)" }
    Write-Host " [✓] ขาไป (เครื่องนี้ → เครื่องนั้น): ลองเข้าจริงแล้ว ใช้ได้ พิมพ์  ssh $Alias"
    if ($hostKey) { Write-Host "     จำเครื่องนี้ด้วยกุญแจ $hostKey (ย้าย IP แล้วตามให้เอง)" }

    if (-not $Both) { return }

    # the other way round: that machine's PUBLIC key goes in here, it gets a name for this PC, and then it really comes in
    [void](Enable-SshLanBack $Alias $Target $os)
}

# --- LAN scanner: every device on the router's network, what it answers on, and how to reach it ---

$script:SshLanScanPorts = @{
    5001 = 'NAS-HTTPS'; 7000 = 'AirPlay'; 8009 = 'Chromecast'
    21 = 'FTP'; 22 = 'SSH'; 23 = 'Telnet'; 80 = 'HTTP'; 102 = 'S7'; 443 = 'HTTPS'; 445 = 'SMB'; 502 = 'Modbus'; 515 = 'LPD'; 554 = 'RTSP'
    631 = 'IPP'; 1883 = 'MQTT'; 3389 = 'RDP'; 4840 = 'OPC-UA'; 5000 = 'UPnP/NAS'; 5900 = 'VNC'; 8008 = 'Chromecast'; 8080 = 'HTTP-8080'
    9100 = 'Printer'; 44818 = 'EtherNet/IP'; 47808 = 'BACnet'
}

function ConvertTo-SshLanUInt32([string]$Ip) {
    $b = [Net.IPAddress]::Parse($Ip).GetAddressBytes()
    [Array]::Reverse($b)
    return [BitConverter]::ToUInt32($b, 0)
}

function ConvertFrom-SshLanUInt32([uint32]$N) {
    $b = [BitConverter]::GetBytes($N)
    [Array]::Reverse($b)
    return ([Net.IPAddress]::new($b)).IPAddressToString
}

# addresses to scan: a.b.c.d/nn, a.b.c.x-y or one address; empty = this PC's own network
function Get-SshLanScanTargets([string]$Range) {
    if (-not $Range) {
        # the home network only (the card the router serves): VirtualBox/VMware/WSL ranges would add ~1000 fake hosts
        # and show this PC several times. Another range can still be typed in the box.
        $cidr = Get-SshLanLocalCidr
        if (-not $cidr) { throw 'ไม่พบวง LAN ของเครื่องนี้' }
        return @(Get-SshLanScanTargets $cidr)
    }
    $Range = $Range.Trim()
    # every number in it is 0-255, said in words before anything tries to use it
    if (@([regex]::Matches(($Range -split '/')[0], '\d+') | Where-Object { $_.Value.Length -gt 9 -or [int]$_.Value -gt 255 }).Count) { throw "ช่วง IP ไม่ถูกต้อง: $Range (แต่ละตัวต้องไม่เกิน 255)" }
    if ($Range -match '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') {
        $prefix = [int]$Matches[2]
        if ($prefix -gt 32) { throw "ช่วง IP ไม่ถูกต้อง: $Range" }
        # shortcut: wider than /22 is cut to the /24 around the address, a /16 sweep would take minutes
        if ($prefix -lt 22) { $prefix = 24 }
        $start = ConvertTo-SshLanUInt32 (ConvertTo-SshLanCidr $Matches[1] $prefix).Split('/')[0]
        $count = [uint32][math]::Pow(2, 32 - $prefix)
        $offsets = if ($count -le 2) { 0..($count - 1) } else { 1..($count - 2) }
        return @($offsets | ForEach-Object { ConvertFrom-SshLanUInt32 ($start + $_) })
    }
    if ($Range -match '^(\d{1,3}\.\d{1,3}\.\d{1,3})\.(\d{1,3})-(\d{1,3})$') {
        $lo = [int]$Matches[2]; $hi = [int]$Matches[3]
        if ($lo -gt $hi -or $hi -gt 255) { throw "ช่วง IP ไม่ถูกต้อง: $Range" }
        $base = $Matches[1]
        return @($lo..$hi | ForEach-Object { "$base.$_" } | Where-Object { [Net.IPAddress]::Parse($_) })
    }
    if ($Range -match '^\d{1,3}(\.\d{1,3}){3}$' -and [Net.IPAddress]::Parse($Range)) { return , $Range }
    throw "ช่วง IP ไม่ถูกต้อง: $Range (ใช้แบบ 192.168.1.0/24 หรือ 192.168.1.1-254)"
}

function Get-SshLanSshBanner([string]$Ip) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        if (-not $c.ConnectAsync($Ip, 22).Wait(800)) { return '' }
        $s = $c.GetStream()
        $s.ReadTimeout = 800
        return [string](New-Object IO.StreamReader($s)).ReadLine()
    } catch { return '' } finally { $c.Close() }
}

# what a machine says on a connection the port check has just opened: the SSH greeting (22), or the web page's title and server
# (80, 8080). Asked the moment the port answers, all machines at once, so a slow one costs one wait and not one wait each, and
# a small device that hangs up on a silent caller is not kept waiting. $Talk = @{ Wait = connections; Open = list; Said = @{} }
function Step-SshLanGreetings([hashtable]$Talk, [int]$Ms = 1000) {
    for ($i = $Talk.Wait.Count - 1; $i -ge 0; $i--) {
        $j = $Talk.Wait[$i]
        if (-not $j.Task.IsCompleted) { continue }
        $Talk.Wait.RemoveAt($i)
        if ($j.Task.IsFaulted -or -not $j.Client.Connected) { continue }
        try {
            $s = $j.Client.GetStream()
            if ($j.Port -ne 22) {
                $req = [Text.Encoding]::ASCII.GetBytes("GET / HTTP/1.0`r`nHost: $($j.Ip)`r`nConnection: close`r`n`r`n")
                $s.Write($req, 0, $req.Length)
            }
            $buf = [byte[]]::new($(if ($j.Port -eq 22) { 512 } else { 8192 }))
            $Talk.Open.Add([pscustomobject]@{ Conn = $j; Stream = $s; Buf = $buf; N = 0; Clock = [Diagnostics.Stopwatch]::StartNew(); Task = $s.ReadAsync($buf, 0, $buf.Length) })
        } catch { }
    }
    for ($i = $Talk.Open.Count - 1; $i -ge 0; $i--) {
        $r = $Talk.Open[$i]
        $done = $r.Clock.ElapsedMilliseconds -ge $Ms
        if ($r.Task.IsCompleted) {
            $got = if ($r.Task.IsFaulted -or $r.Task.IsCanceled) { 0 } else { [int]$r.Task.Result }
            $r.N += $got
            if (-not $got -or $r.N -ge $r.Buf.Length -or ($r.Conn.Port -eq 22 -and $r.Buf[0..($r.N - 1)] -contains 10)) { $done = $true }
            elseif (-not $done) { try { $r.Task = $r.Stream.ReadAsync($r.Buf, $r.N, $r.Buf.Length - $r.N) } catch { $done = $true } }
        }
        if (-not $done) { continue }
        $text = [Text.Encoding]::UTF8.GetString($r.Buf, 0, $r.N)
        $Talk.Said["$($r.Conn.Ip)|$($r.Conn.Port)"] = $(if ($r.Conn.Port -eq 22) { ($text -split "`r?`n")[0] } else { ConvertTo-SshLanWebHint $text })
        $Talk.Open.RemoveAt($i)
    }
}

# NetBIOS node status (UDP 137): Windows machines answer with their name even when the router has no reverse DNS
function Get-SshLanNetBiosNames([string[]]$Ips, [int]$Ms = 1200) { return Read-SshLanNetBiosNames (Start-SshLanNetBiosQuery $Ips) $Ms }

function Start-SshLanNetBiosQuery([string[]]$Ips) {
    if (-not $Ips) { return $null }
    $query = [byte[]]((0x13, 0x37, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20, 0x43, 0x4B) + (, 0x41 * 30) + (0, 0, 0x21, 0, 1))
    $u = New-Object System.Net.Sockets.UdpClient(0)
    # SIO_UDP_CONNRESET off: a host without NetBIOS answers ICMP unreachable, which would break Receive
    [void]$u.Client.IOControl(-1744830452, [byte[]](0, 0, 0, 0), $null)
    # the answers wait in the socket until they are read
    $u.Client.ReceiveBufferSize = 262144
    foreach ($ip in $Ips) { try { [void]$u.Send($query, $query.Length, $ip, 137) } catch { } }
    return $u
}

# $Ms = how long to keep listening; what already arrived is always read
function Read-SshLanNetBiosNames($Query, [int]$Ms = 1200) {
    $names = @{}
    $u = $Query
    if (-not $u) { return $names }
    try {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            if ($u.Available -eq 0) { if ($clock.ElapsedMilliseconds -ge $Ms) { break }; Start-Sleep -Milliseconds 20; continue }
            $from = New-Object System.Net.IPEndPoint([Net.IPAddress]::Any, 0)
            try { $r = $u.Receive([ref]$from) } catch { continue }
            if ($r.Length -lt 57) { continue }
            for ($i = 0; $i -lt $r[56]; $i++) {
                $o = 57 + 18 * $i
                if ($o + 18 -gt $r.Length) { break }
                # suffix 0x00 = workstation name; flag 0x80 = group (workgroup) name, skip it
                if ($r[$o + 15] -eq 0 -and -not ($r[$o + 16] -band 0x80)) {
                    $names[$from.Address.ToString()] = [Text.Encoding]::ASCII.GetString($r, $o, 15).Trim()
                    break
                }
            }
        }
    } finally { $u.Close() }
    return $names
}

# phones and tablets use a private random MAC per Wi-Fi network: the locally-administered bit is set (x2, x6, xA, xE)
function Test-SshLanRandomMac([string]$Mac) {
    return [bool]($Mac -match '^.[26AEae]')
}

# the device's own web page often names it (router model, printer, NAS): Server header and <title>
# shortcut: plain HTTP only, HTTPS needs a TLS handshake; add it when HTTPS-only devices matter
function Get-SshLanHttpHint([string]$Ip, [int]$Port) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        if (-not $c.ConnectAsync($Ip, $Port).Wait(800)) { return '' }
        $s = $c.GetStream()
        $s.ReadTimeout = 1000
        $req = [Text.Encoding]::ASCII.GetBytes("GET / HTTP/1.0`r`nHost: $Ip`r`nConnection: close`r`n`r`n")
        $s.Write($req, 0, $req.Length)
        $buf = New-Object byte[] 8192
        $n = 0
        try { while ($n -lt $buf.Length) { $r = $s.Read($buf, $n, $buf.Length - $n); if ($r -le 0) { break }; $n += $r } } catch { }
        return ConvertTo-SshLanWebHint ([Text.Encoding]::UTF8.GetString($buf, 0, $n))
    } catch { return '' } finally { $c.Close() }
}

function ConvertTo-SshLanWebHint([string]$text) {
    $title = [regex]::Match($text, '(?is)<title[^>]*>\s*(.*?)\s*</title>').Groups[1].Value -replace '\s+', ' '
    $server = [regex]::Match($text, '(?im)^Server:\s*(.+?)\s*$').Groups[1].Value
    $hint = (@($title, $server) | Where-Object { $_ } | Select-Object -Unique) -join ' / '
    if ($hint.Length -gt 60) { $hint = $hint.Substring(0, 60) + '…' }
    return $hint
}

function Get-SshLanOsGuess([string]$Banner, [int[]]$Ports) {
    if ($Banner -match '(?i)for_windows') { return 'Windows' }
    if ($Banner -match '(?i)(ubuntu|debian|raspbian|fedora|alpine|freebsd)') { return (Get-Culture).TextInfo.ToTitleCase($Matches[1].ToLower()) }
    if ($Banner -match '(?i)dropbear') { return 'Linux (embedded)' }
    if ($Banner) { return 'Linux / macOS' }
    if ($Ports -contains 3389 -or $Ports -contains 445) { return 'Windows' }
    return ''
}

# --- identity: a machine is its MAC plus its SSH host key; an address is only a cache ---
# DHCP may hand the same address to another machine tomorrow. A name that follows an address therefore
# follows the wrong machine. The functions below let a name follow the machine, and prove it before moving.

# SHA256 fingerprint of a key line, the same text `ssh-keygen -lf` prints ("SHA256:..."), without needing ssh-keygen
function Get-SshLanKeyFingerprint([string]$Line) {
    if (-not "$Line".Trim()) { return '' }
    $m = [regex]::Match("$Line", '(?:^|\s)(ssh-[a-z0-9-]+|ecdsa-sha2-[a-z0-9]+|sk-[a-z0-9@.\-]+)\s+([A-Za-z0-9+/=]{40,})')
    if (-not $m.Success) { return '' }
    try { $blob = [Convert]::FromBase64String($m.Groups[2].Value) } catch { return '' }
    if ($blob.Length -lt 32) { return '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash($blob) } finally { $sha.Dispose() }
    return 'SHA256:' + [Convert]::ToBase64String($hash).TrimEnd('=')
}

# the app's own note inside a Host block: which MAC and host key this name belongs to (ssh ignores '#' lines,
# other tools leave it alone, and the binding survives this app's data folder being cleared)
function Format-SshLanHostMeta([string]$Mac, [string]$HostKey, [string]$Name) {
    $parts = @()
    if ("$Mac" -match '^([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2}$') { $parts += 'mac=' + $Mac.ToUpper().Replace(':', '-') }
    if ("$HostKey" -match '^SHA256:[A-Za-z0-9+/]{43}$') { $parts += "hostkey=$HostKey" }
    $safe = ("$Name" -replace '[^A-Za-z0-9._-]', '-').Trim('-')
    if ($safe) { $parts += "name=$safe" }
    if (-not $parts.Count) { return '' }
    return '# ssh-lan ' + ($parts -join ' ')
}

# values that fail their pattern are dropped, never trusted: this line can be typed by anyone
function ConvertFrom-SshLanHostMeta([string]$Text) {
    $h = @{ Mac = ''; HostKey = ''; Name = '' }
    $line = [regex]::Match("$Text", '(?m)^\s*#\s*ssh-lan\b([^\r\n]*)')
    if (-not $line.Success) { return $h }
    foreach ($p in [regex]::Matches($line.Groups[1].Value, '(\w+)=([^\s]+)')) {
        $k = $p.Groups[1].Value.ToLower()
        $v = $p.Groups[2].Value
        if ($k -eq 'mac' -and $v -match '^([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2}$') { $h.Mac = $v.ToUpper().Replace(':', '-') }
        if ($k -eq 'hostkey' -and $v -match '^SHA256:[A-Za-z0-9+/]{43}$') { $h.HostKey = $v }
        if ($k -eq 'name' -and $v -match '^[A-Za-z0-9._-]{1,64}$') { $h.Name = $v }
    }
    return $h
}

# stdout lines of a native program, its stderr thrown away. Windows PowerShell 5.1 turns a native program's
# stderr into a terminating NativeCommandError even with 2>$null, and ssh-keyscan writes its banner there on
# every call: going through a process is what lets this app read a host key at all
function Invoke-SshLanNative([string]$Exe, [string[]]$ArgList, [int]$TimeoutMs = 8000, [switch]$WithError) {
    # the exit code of the call just made, for callers that care whether ssh opened the door (-1: never ran).
    # global, not script: the key-exchange steps run inside GetNewClosure blocks, where $script: answers with the
    # value it had when the closure was built — a stale 0 would report a refused login as a success
    $global:SshLanNativeExit = -1
    if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { return @() }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (@($ArgList | ForEach-Object { if ("$_" -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { "$_" } }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    try {
        [void]$p.Start()
        # both pipes are drained at the same time: a child that fills the one nobody reads stops writing
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) { try { $p.Kill() } catch { } }
        # a program it left running can hold the pipes open after it has ended: what has not come by now is not waited for
        try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($outTask, $errTask), 3000) } catch { }
        $err = $(if ($errTask.IsCompleted) { [string]$errTask.Result } else { '' })
        $text = $(if ($outTask.IsCompleted) { [string]$outTask.Result } else { '' })
        try { if ($p.HasExited) { $global:SshLanNativeExit = $p.ExitCode } } catch { }
        # stderr is sometimes the answer itself (ssh explains why it refused), so a caller can ask for it
        if ($WithError -and $err) { $text = ($text + "`n" + $err).Trim() }
        return @($text -split "`r?`n" | Where-Object { $_ })
    } catch { return @() } finally { try { $p.Dispose() } catch { } }
}

# the key a machine presents right now (ed25519 preferred, the key this app pins)
function Get-SshLanRemoteHostKey([string]$Ip, [int]$Port = 22) {
    if (-not $Ip) { return '' }
    $ks = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keyscan.exe'
    if (-not (Test-Path -LiteralPath $ks)) { return '' }
    foreach ($l in @(Invoke-SshLanNative $ks @('-T', '3', '-p', "$Port", '-t', 'ed25519', $Ip))) { $f = Get-SshLanKeyFingerprint ([string]$l); if ($f) { return $f } }
    foreach ($l in @(Invoke-SshLanNative $ks @('-T', '3', '-p', "$Port", $Ip))) { $f = Get-SshLanKeyFingerprint ([string]$l); if ($f) { return $f } }
    return ''
}

# the same for many machines on one port: ssh-keyscan asks them all at once. Returns address -> fingerprint
function Get-SshLanRemoteHostKeys([string[]]$Ips, [int]$Port = 22) {
    $found = @{}
    $ks = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keyscan.exe'
    if (-not $Ips -or -not (Test-Path -LiteralPath $ks)) { return $found }
    foreach ($type in @('-t', 'ed25519'), @()) {
        $ask = @($Ips | Where-Object { -not $found.ContainsKey($_) })
        if (-not $ask) { break }
        foreach ($l in @(Invoke-SshLanNative $ks (@('-T', '3', '-p', "$Port") + $type + $ask) 12000)) {
            $addr = ([string]$l -split '\s+')[0] -replace '^\[(.+)\](:\d+)?$', '$1'
            $f = Get-SshLanKeyFingerprint ([string]$l)
            if ($f -and -not $found.ContainsKey($addr)) { $found[$addr] = $f }
        }
    }
    return $found
}

# fingerprints already pinned for an address in known_hosts (hashed entries cannot be looked up by name: skipped)
function Get-SshLanKnownHostKeys([string]$HostName, [int]$Port = 22, [string]$Path = '') {
    if (-not $Path) { $Path = Join-Path $env:USERPROFILE '.ssh\known_hosts' }
    if (-not $HostName -or -not (Test-Path -LiteralPath $Path)) { return @() }
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($line in @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)) {
        if (-not $line -or $line.StartsWith('#') -or $line.StartsWith('|1|')) { continue }
        $parts = $line -split '\s+'
        if ($parts.Count -lt 3) { continue }
        foreach ($h in ($parts[0] -split ',')) {
            $name = $h; $p = 22
            $m = [regex]::Match($h, '^\[(.+)\]:(\d+)$')
            if ($m.Success) { $name = $m.Groups[1].Value; $p = [int]$m.Groups[2].Value }
            if ($p -eq $Port -and $name -eq $HostName) {
                $f = Get-SshLanKeyFingerprint ($parts[1] + ' ' + $parts[2])
                if ($f -and -not $found.Contains($f)) { $found.Add($f) }
            }
        }
    }
    return @($found)
}

# rewrite the address and (when given) the MAC/host-key note of one Host block, leaving every other block alone
function Set-SshLanHostAddress([string]$Alias, [string]$Ip, [string]$Mac = '', [string]$HostKey = '', [string]$Name = '', [string]$Path = '') {
    if (-not $Path) { $Path = Join-Path $env:USERPROFILE '.ssh\config' }
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $text = [IO.File]::ReadAllText($Path)
    $m = Find-SshLanHostBlock $text $Alias
    if (-not $m) { return $false }
    $block = $m.Value
    if ($block -notmatch '(?im)^\s*HostName\s+\S+') { return $false }
    Backup-SshLanFile $Path
    $new = ([regex]'(?im)^(\s*HostName\s+)\S+').Replace($block, "`${1}$Ip", 1)
    $meta = Format-SshLanHostMeta $Mac $HostKey $Name
    if ($meta) {
        if ($new -match '(?m)^\s*#\s*ssh-lan\b.*$') {
            $new = [regex]::Replace($new, '(?m)^\s*#\s*ssh-lan\b.*$', $meta, 1)
        } else {
            $new = $new.TrimEnd() + "`r`n  $meta`r`n" + $(if ($m.Index + $m.Length -lt $text.Length) { "`r`n" } else { '' })
        }
    }
    [IO.File]::WriteAllText($Path, $text.Substring(0, $m.Index) + $new + $text.Substring($m.Index + $m.Length))
    return $true
}

# the address of a MAC in Windows' own neighbour table (fresh, no scan needed)
function Get-SshLanNeighborByMac([string]$Mac) {
    if ("$Mac" -notmatch '^([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2}$') { return '' }
    $want = $Mac.ToUpper().Replace(':', '-')
    $n = @(Get-SshLanNeighbors |
        Where-Object { "$($_.LinkLayerAddress)".ToUpper().Replace(':', '-') -eq $want -and "$($_.State)" -ne 'Unreachable' })[0]
    if ($n) { return [string]$n.IPAddress }
    return ''
}

# a name on the LAN as it resolves right now: DNS first (routers often register DHCP names), then mDNS
function Resolve-SshLanName([string]$Name) {
    if (-not "$Name".Trim() -or "$Name" -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { return '' }
    try {
        $a = @([Net.Dns]::GetHostAddresses($Name) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0]
        if ($a -and -not [Net.IPAddress]::IsLoopback($a)) { return $a.IPAddressToString }
    } catch { }
    return (Resolve-SshLanMdns $Name)
}

# --- mDNS (RFC 6762): one A query, so a name like box-a.local still resolves after DHCP moves the machine ---
function New-SshLanMdnsQuery([string]$Name) {
    $n = "$Name".Trim().TrimEnd('.')
    if (-not $n -or $n.Length -gt 253) { throw "ชื่อไม่ถูกต้อง: $Name" }
    $b = New-Object System.Collections.Generic.List[byte]
    foreach ($x in 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0) { $b.Add([byte]$x) }
    foreach ($label in ($n -split '\.')) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($label)
        if (-not $bytes.Length -or $bytes.Length -gt 63) { throw "ชื่อไม่ถูกต้อง: $Name" }
        $b.Add([byte]$bytes.Length)
        foreach ($y in $bytes) { $b.Add($y) }
    }
    $b.Add(0)
    foreach ($x in 0, 1, 0, 1) { $b.Add([byte]$x) }
    return $b.ToArray()
}

# a DNS name at $Offset, following compression pointers (a malformed pointer stops instead of looping)
function Read-SshLanDnsName([byte[]]$Packet, [ref]$Offset) {
    $labels = @(); $o = [int]$Offset.Value; $next = -1; $jumps = 0
    while ($o -ge 0 -and $o -lt $Packet.Length) {
        $len = [int]$Packet[$o]
        if ($len -eq 0) { $o++; break }
        if (($len -band 0xC0) -eq 0xC0) {
            if ($o + 1 -ge $Packet.Length) { break }
            $ptr = (($len -band 0x3F) -shl 8) -bor [int]$Packet[$o + 1]
            if ($next -lt 0) { $next = $o + 2 }
            $jumps++
            if ($jumps -gt 8 -or $ptr -ge $Packet.Length) { $o = $next; break }
            $o = $ptr
            continue
        }
        if ($o + 1 + $len -gt $Packet.Length) { break }
        $labels += [Text.Encoding]::ASCII.GetString($Packet, $o + 1, $len)
        $o += 1 + $len
    }
    $Offset.Value = if ($next -ge 0) { $next } else { $o }
    return ($labels -join '.')
}

# A records and PTR targets from a DNS/mDNS packet
function ConvertFrom-SshLanMdns([byte[]]$Packet) {
    $records = @()
    if (-not $Packet -or $Packet.Length -lt 12) { return $records }
    $qd = ([int]$Packet[4] -shl 8) -bor [int]$Packet[5]
    $an = ([int]$Packet[6] -shl 8) -bor [int]$Packet[7]
    $off = 12
    for ($i = 0; $i -lt $qd; $i++) {
        $r = [ref]$off; [void](Read-SshLanDnsName $Packet $r); $off = $r.Value + 4
        if ($off -gt $Packet.Length) { return $records }
    }
    for ($i = 0; $i -lt $an; $i++) {
        $r = [ref]$off; $name = Read-SshLanDnsName $Packet $r; $off = $r.Value
        if ($off + 10 -gt $Packet.Length) { break }
        $type = ([int]$Packet[$off] -shl 8) -bor [int]$Packet[$off + 1]
        $rdlen = ([int]$Packet[$off + 8] -shl 8) -bor [int]$Packet[$off + 9]
        $rd = $off + 10
        if ($rd + $rdlen -gt $Packet.Length) { break }
        $val = ''
        if ($type -eq 1 -and $rdlen -eq 4) {
            $val = "$([int]$Packet[$rd]).$([int]$Packet[$rd + 1]).$([int]$Packet[$rd + 2]).$([int]$Packet[$rd + 3])"
        } elseif ($type -eq 12) {
            $p = [ref]$rd; $val = Read-SshLanDnsName $Packet $p
        }
        $records += [pscustomobject]@{ Name = $name; Type = $type; Address = $val }
        $off = $rd + $rdlen
    }
    return $records
}

function Resolve-SshLanMdns([string]$Name, [int]$TimeoutMs = 700) {
    if (-not "$Name".Trim()) { return '' }
    $n = if ("$Name" -match '\.local$') { "$Name" } else { "$Name.local" }
    $u = New-Object System.Net.Sockets.UdpClient
    try {
        $u.Client.ReceiveTimeout = $TimeoutMs
        # responders answer the multicast group, so listen where they send: 5353, shared with the mDNS service
        try {
            $u.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::Socket, [Net.Sockets.SocketOptionName]::ReuseAddress, $true)
            $u.Client.Bind((New-Object System.Net.IPEndPoint ([Net.IPAddress]::Any), 5353))
            $u.JoinMulticastGroup([Net.IPAddress]::Parse('224.0.0.251'))
        } catch { }
        $q = New-SshLanMdnsQuery $n
        $ep = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Parse('224.0.0.251')), 5353
        [void]$u.Send($q, $q.Length, $ep)
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        while ((Get-Date) -lt $deadline) {
            try {
                $remote = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Any), 0
                $data = $u.Receive([ref]$remote)
            } catch { break }
            $hit = @(ConvertFrom-SshLanMdns $data | Where-Object { $_.Type -eq 1 -and $_.Address -and $_.Name.TrimEnd('.').ToLower() -eq $n.ToLower() })[0]
            if ($hit) { return [string]$hit.Address }
        }
    } catch { } finally { $u.Close() }
    return ''
}

# resolve a saved name/MAC to the address that answers right now, and say how it was found
# a pinned host key is checked before an address is believed: the same address may now be another machine
function Resolve-SshLanTarget {
    param([string]$Alias = '', [string]$Mac = '', [string]$Name = '', [string]$LastIp = '', [int]$Port = 22, [string]$ExpectedHostKey = '')
    $cands = New-Object System.Collections.Generic.List[object]
    if ($Mac) { $n = Get-SshLanNeighborByMac $Mac; if ($n) { $cands.Add(@{ Ip = $n; How = 'ARP (MAC ตรง)'; Verified = $false }) } }
    if ($LastIp -match '^\d{1,3}(\.\d{1,3}){3}$') { $cands.Add(@{ Ip = $LastIp; How = 'ที่อยู่ล่าสุด'; Verified = $false }) }
    if ($Name) { $n = Resolve-SshLanName $Name; if ($n) { $cands.Add(@{ Ip = $n; How = 'ชื่อในวง'; Verified = $false }) } }
    $reachable = $null
    $mismatch = ''
    foreach ($c in $cands) {
        if ("$($c.Ip)" -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
        if ((Get-SshLanPortState $c.Ip $Port 900) -ne 'open') { continue }
        if (-not $reachable) { $reachable = $c }
        if (-not $ExpectedHostKey) { return [pscustomobject]@{ Ip = $c.Ip; How = $c.How; Verified = $false; Why = '' } }
        $now = Get-SshLanRemoteHostKey $c.Ip $Port
        if ($now -and $now -eq $ExpectedHostKey) { return [pscustomobject]@{ Ip = $c.Ip; How = $c.How; Verified = $true; Why = '' } }
        # the card behind that address answered ARP with our MAC: same machine, so a new key means it was reinstalled
        if ($now -and $c.How -like 'ARP*') { return [pscustomobject]@{ Ip = $c.Ip; How = $c.How; Verified = $true; Why = 'MAC ตรง แต่ host key เปลี่ยน (ติดตั้ง SSH ใหม่?)' } }
        if (-not $mismatch) { $mismatch = "ที่ $($c.Ip) ตอบ SSH แต่ host key ไม่ตรงกับที่จำไว้: ที่อยู่นั้นอาจเป็นเครื่องอื่นแล้ว" }
    }
    # a pinned key that matched nowhere never quietly becomes "the address that answered": the name stays put
    if ($mismatch) { return [pscustomobject]@{ Ip = ''; How = ''; Verified = $false; Why = "$mismatch (จึงไม่เชื่อมต่อให้เอง — ตรวจที่เครื่องนั้นก่อน หรือลบชื่อเดิมใน ~/.ssh/config แล้วจับคู่ใหม่)" } }
    if ($reachable) { return [pscustomobject]@{ Ip = $reachable.Ip; How = $reachable.How; Verified = $false; Why = '' } }
    return [pscustomobject]@{ Ip = ''; How = ''; Verified = $false; Why = 'ไม่พบเครื่องนี้ในวง LAN ตอนนี้' }
}

function Test-SshLanSameName([string]$Alias, [string]$Name) {
    $n = ("$Name" -replace '\.(local|lan|home)$', '').ToLower()
    $a = ("$Alias" -replace '[^a-z0-9-]', '-').ToLower()
    return [bool]($n -and $a -eq $n)
}

# which name in ssh config belongs to the machine just seen at $Ip, when that name still points elsewhere?
# proof order: the note's MAC, the pinned host key, then the machine's own name (still checked by the key later)
# -Probe and -IsAlive are injected so this stays testable without a network
function Find-SshLanAliasMove {
    param([string]$Ip, [string]$Mac, [string]$Name, [object[]]$Known, [hashtable]$Paired,
        [scriptblock]$Probe = $null, [scriptblock]$IsAlive = $null, [scriptblock]$KnownKey = $null)
    if (-not $Ip -or -not $Paired -or -not $Paired.Count) { return $null }
    $probe = if ($Probe) { $Probe } else { { param($a, $p) Get-SshLanRemoteHostKey $a $p } }
    $alive = if ($IsAlive) { $IsAlive } else { { param($a, $p) (Get-SshLanPortState $a $p 800) -eq 'open' } }
    $pin = if ($KnownKey) { $KnownKey } else { { param($h, $p) @(Get-SshLanKnownHostKeys $h $p)[0] } }
    foreach ($p in @($Paired.Values)) {
        if (-not $p -or -not $p.Alias -or $p.HostName -eq $Ip) { continue }
        # a laptop has one MAC for its cable and another for Wi-Fi: its own identity says it is the same one, once the old address is quiet
        # (two cards copied from one image carry the same identity: then the machine's own name must not say otherwise)
        $plain = { param($s) ("$s" -replace '\.(local|lan|home)$', '' -replace '[^A-Za-z0-9._-]', '-').Trim('-') }
        $other = $Name -and $p.MetaName -and (& $plain $Name) -ne (& $plain $p.MetaName)
        if ($Mac -and $p.Mac -and $p.Mac -ne $Mac -and -not $other -and $p.HostKey -and (& $probe $Ip $p.Port) -eq $p.HostKey -and -not (& $alive $p.HostName $p.Port)) { return [pscustomobject]@{ Pair = $p; Why = 'การ์ดเครือข่ายอื่นของเครื่องเดิม (host key ตรง)'; Verified = $true } }
        # a name already following another machine is never stolen
        $bound = @($Known | Where-Object { $_ -and $_.PairAlias -eq $p.Alias -and $_.Mac -and $Mac -and $_.Mac -ne $Mac })[0]
        if ($bound) { continue }
        if ($Mac -and $p.Mac) {
            if ($p.Mac -eq $Mac) { return [pscustomobject]@{ Pair = $p; Why = 'MAC เดียวกับที่จับคู่ไว้'; Verified = $true } }
            continue
        }
        if (-not $Mac -or $p.Mac -or -not $Name) { continue }
        $expected = @($(if ($p.HostKey) { $p.HostKey } else { & $pin $p.HostName $p.Port }) | Where-Object { $_ })
        if ($expected.Count) {
            # a pin exists: only an exact match may take this name. A mismatch is another machine at that address.
            $now = & $probe $Ip $p.Port
            if ($now -and ($expected -contains $now)) { return [pscustomobject]@{ Pair = $p; Why = 'host key ตรงกับที่เคยจับคู่'; Verified = $true } }
            continue
        }
        # last resort: the name matches and its old address went quiet. Still checked by the key on first use.
        if ((Test-SshLanSameName $p.Alias $Name) -and -not (& $alive $p.HostName $p.Port)) {
            return [pscustomobject]@{ Pair = $p; Why = 'ชื่อตรงกัน และที่อยู่เดิมไม่ตอบแล้ว'; Verified = $false }
        }
    }
    return $null
}

# a name that looks like this machine (same name) but was not adopted because its pinned key does not match:
# said out loud, so nobody is left wondering why `ssh <name>` still goes to the old address
function Get-SshLanAliasBlocked {
    param([string]$Ip, [string]$Name, [hashtable]$Paired, [scriptblock]$Probe = $null, [scriptblock]$KnownKey = $null)
    if (-not $Ip -or -not $Name -or -not $Paired -or -not $Paired.Count) { return '' }
    $probe = if ($Probe) { $Probe } else { { param($a, $p) Get-SshLanRemoteHostKey $a $p } }
    $pin = if ($KnownKey) { $KnownKey } else { { param($h, $p) @(Get-SshLanKnownHostKeys $h $p)[0] } }
    foreach ($p in @($Paired.Values)) {
        if (-not $p -or -not $p.Alias -or $p.HostName -eq $Ip) { continue }
        if (-not (Test-SshLanSameName $p.Alias $Name)) { continue }
        $expected = @($(if ($p.HostKey) { $p.HostKey } else { & $pin $p.HostName $p.Port }) | Where-Object { $_ })
        if (-not $expected.Count) { continue }
        $now = & $probe $Ip $p.Port
        if (-not $now -or ($expected -contains $now)) { continue }
        return "ชื่อ $($p.Alias) ยังชี้ $($p.HostName) — ที่ $Ip ชื่อเดียวกันแต่ host key ไม่ตรงกับที่จำไว้ (เครื่องเดิมติดตั้ง SSH ใหม่ หรือที่อยู่นี้เป็นเครื่องอื่น) จึงไม่ย้ายชื่อให้เอง"
    }
    return ''
}

# HostName -> Host alias and User of every machine already paired in ~/.ssh/config
function Get-SshLanPairedHosts {
    $map = @{}
    $conf = Join-Path $env:USERPROFILE '.ssh\config'
    if (-not (Test-Path -LiteralPath $conf)) { return $map }
    foreach ($b in [regex]::Matches([IO.File]::ReadAllText($conf), '(?ms)^[ \t]*(?i:Host)[ \t]+(\S+)[^\n]*\n(.*?)(?=^[ \t]*(?i:Host|Match)\s|\z)')) {
        $h = [regex]::Match($b.Groups[2].Value, '(?im)^\s*HostName\s+(\S+)')
        $u = [regex]::Match($b.Groups[2].Value, '(?im)^\s*User\s+"?([^"\r\n]+?)"?\s*$')
        $pt = [regex]::Match($b.Groups[2].Value, '(?im)^\s*Port\s+(\d+)')
        # written by this app (its own key), not a name the person made for something else. Of two names for one address this one counts
        $ours = Test-SshLanOwnHostBlock $b.Groups[2].Value
        if ($h.Success -and (-not $map.ContainsKey($h.Groups[1].Value) -or ($ours -and -not $map[$h.Groups[1].Value].Ours))) {
            $meta = ConvertFrom-SshLanHostMeta $b.Groups[2].Value
            $map[$h.Groups[1].Value] = [pscustomobject]@{
                Alias = $b.Groups[1].Value; User = $u.Groups[1].Value; HostName = $h.Groups[1].Value
                Port = $(if ($pt.Success) { [int]$pt.Groups[1].Value } else { 22 })
                Mac = $meta.Mac; HostKey = $meta.HostKey; MetaName = $meta.Name
                Ours = $ours
            }
        }
    }
    return $map
}

# an ssh-config name belongs to a machine, not an address: once proven on a MAC it follows that MAC (DHCP moves),
# and an address that never proved it only gets the name while it answers on the alias's SSH port
function Resolve-SshLanPair([string]$Ip, [int[]]$Ports, [string]$Mac, [object[]]$Known, [hashtable]$Paired) {
    if ($Mac) {
        $k = @($Known | Where-Object { $_.Mac -eq $Mac -and $_.PairAlias })[0]
        $p = if ($k) { @($Paired.Values | Where-Object { $_.Alias -eq $k.PairAlias })[0] }
        if ($p) { return [pscustomobject]@{ Pair = $p; Moved = ($p.HostName -ne $Ip) } }
    }
    $p = $Paired[$Ip]
    if (-not $p) { return $null }
    # another MAC still holds this alias on a *different* IP → do not steal. Same IP + new MAC (NIC/ARP) may reclaim.
    $heldElsewhere = @($Known | Where-Object {
        $_.PairAlias -eq $p.Alias -and $_.Mac -and $_.Mac -ne $Mac -and $_.Ip -and $_.Ip -ne $Ip -and
        (Test-SshLanRecentlySeen ([string]$_.LastSeen))
    }).Count
    if ($heldElsewhere) { return $null }
    if ($Ports -contains $p.Port) { return [pscustomobject]@{ Pair = $p; Moved = $false } }
    return $null
}

# before 'open SSH' or 'pair': empty when an SSH server answers, otherwise why it cannot work
function Get-SshLanNoSshReason([string]$Ip, [int]$Port = 22) {
    switch (Get-SshLanPortState $Ip $Port 3000) {
        'open' { return '' }
        'refused' { return "$Ip ปฏิเสธพอร์ต ${Port}: เครื่องนั้นไม่ได้เปิด SSH server (Windows: OpenSSH Server, Android: sshd ใน Termux) จึงเปิด SSH หรือจับคู่ไปหาไม่ได้ ถ้าเครื่องนั้นแค่ต่อเข้ามาหาเครื่องนี้ ไม่ต้องจับคู่ฝั่งนี้" }
        default { return "$Ip ไม่มีอะไรตอบที่พอร์ต ${Port}: เครื่องปิด/หลับ หรือไฟร์วอลล์ของเครื่องนั้นทิ้งการเชื่อมต่อ หรือไม่ได้เปิด SSH server" }
    }
}

# the same check for an ssh-config name: ask ssh where the name really goes (host and port), skip when a jump host is used
function Get-SshLanAliasNoSshReason([string]$Alias) {
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    if (-not (Test-Path -LiteralPath $ssh)) { return '' }
    $h = @{}
    foreach ($l in @(Invoke-SshLanNative $ssh @('-G', $Alias))) { $p = ([string]$l) -split ' ', 2; if ($p.Count -eq 2 -and -not $h.ContainsKey($p[0])) { $h[$p[0]] = $p[1].Trim() } }
    if (-not $h['hostname'] -or $h['proxyjump'] -or ($h['proxycommand'] -and $h['proxycommand'] -ne 'none')) { return '' }
    $port = 22; if (-not [int]::TryParse([string]$h['port'], [ref]$port)) { $port = 22 }
    return (Get-SshLanNoSshReason $h['hostname'] $port)
}

# devices.json LastSeen: a machine silent for a day is gone from the list (the record stays for Wake-on-LAN)
function Test-SshLanRecentlySeen([string]$LastSeen, [datetime]$Now = (Get-Date), [int]$Hours = 24) {
    $t = [datetime]::MinValue
    if (-not [datetime]::TryParse($LastSeen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$t)) { return $false }
    return ($Now - $t).TotalHours -le $Hours
}

# another MAC held this IP within a day: a fixed IP inside the router's DHCP pool, handed out while its owner slept
function Get-SshLanIpClash([string]$Ip, [string]$Mac, [object[]]$Known, [datetime]$Now = (Get-Date)) {
    if (-not $Mac) { return $null }
    return @($Known | Where-Object { $_.Ip -eq $Ip -and $_.Mac -and $_.Mac -ne $Mac -and (Test-SshLanRecentlySeen ([string]$_.LastSeen) $Now) })[0]
}

function Get-SshLanIpClashText($Other) {
    $who = if ($Other.Name) { "$($Other.Name) (MAC $($Other.Mac))" } else { "MAC $($Other.Mac)" }
    "IP ชน: $who ก็ใช้ IP $($Other.Ip) ภายใน 24 ชม. ถ้าเครื่องใดตั้ง IP เอง ให้จองไว้ใน router (DHCP reservation) หรือย้ายไปนอกช่วงที่ router แจก ไม่งั้นสองเครื่องจะหลุดสลับกัน"
}

# point an ssh-config Host at the address its machine moved to (backup first, other hosts untouched)
function Set-SshLanHostName([string]$Alias, [string]$Ip, [string]$Path = (Join-Path $env:USERPROFILE '.ssh\config')) {
    return (Set-SshLanHostAddress $Alias $Ip '' '' '' $Path)
}

function Get-SshLanKnownDevicesPath { Join-Path (Initialize-SshLanDataDirectory) 'devices.json' }

function Read-SshLanKnownDevices {
    $path = Get-SshLanKnownDevicesPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    # Windows PowerShell passes a JSON array down the pipeline as one object: unroll it first
    try { return @(ConvertFrom-SshLanJsonList (Read-SshLanText $path)) } catch { return @() }
}

# the only way devices.json is written: the scan and the map write it from different threads, so each change is made on
# what the file holds at that moment, one writer at a time. $Change gets the current list and returns the new one
function Update-SshLanKnownDevices([scriptblock]$Change) {
    $gate = New-Object Threading.Mutex($false, 'Local\SshLanDevices')
    $held = $false
    try {
        try { $held = $gate.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $held = $true }
        $list = @(& $Change @(Read-SshLanKnownDevices))
        Write-SshLanText (Get-SshLanKnownDevicesPath) (ConvertTo-Json -InputObject $list -Depth 3)
    } finally { if ($held) { $gate.ReleaseMutex() }; $gate.Dispose() }
}

# a row that can be shown before the sweep is over: what was remembered, and whether the machine answered just now
function New-SshLanEarlyRow($Known, [hashtable]$Paired, [bool]$Online) {
    $pair = if ($Known.PairAlias) { @($Paired.Values | Where-Object { $_.Alias -eq $Known.PairAlias })[0] }
    return [pscustomobject]@{
        Online = $Online; Dot = $(if ($Online) { '#4ADE80' } else { '#6B7487' }); Name = [string]$Known.Name; NameFrom = ''; Ip = [string]$Known.Ip
        Mac = [string]$Known.Mac; Os = [string]$Known.Os; Ttl = 0; Ports = [int[]]@(); Services = ''
        Alias = $(if ($pair) { $pair.Alias } else { '' }); User = $(if ($pair) { $pair.User } else { '' }); Note = 'กำลังตรวจ'
        Evidence = $(if ($Online) { 'ตอบ: ping (กำลังตรวจต่อ)' } else { 'เคยเห็นในสแกนก่อน (กำลังตรวจ)' }); Clash = ''
        HostKey = [string]$Known.HostKey; MovedFrom = ''
    }
}

# PS 5.1 ConvertFrom-Json of a JSON array often stays one Object[] that @() and the pipeline will not unroll
function ConvertFrom-SshLanJsonList([string]$Text) {
    if (-not "$Text".Trim()) { return @() }
    $raw = $Text | ConvertFrom-Json
    if ($null -eq $raw) { return @() }
    if ($raw -is [System.Array]) { return [object[]]$raw }
    return @($raw)
}

# ranges.json: [{ "cidr": "a.b.c.0/24", "safe": true, "label": "..." }]. A safe range (machines on a production line)
# only gets ARP and slow pings, never a TCP packet. No file = this PC's own network, not safe
function Get-SshLanRangesConfig {
    $path = Join-Path (Get-SshLanDataDirectory) 'ranges.json'
    if (Test-Path -LiteralPath $path) {
        try {
            # Windows PowerShell passes a JSON array down the pipeline as one object: unroll it first
            $items = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            return @(@($items) | Where-Object { "$($_.cidr)" -match '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$' } |
                ForEach-Object { @{ cidr = [string]$_.cidr; safe = [bool]$_.safe; label = [string]$_.label } })
        } catch { throw "อ่าน $path ไม่ได้: $($_.Exception.Message)" }
    }
    $own = Get-SshLanLocalCidr
    return @(if ($own) { @{ cidr = $own; safe = $false; label = 'วงของเครื่องนี้' } })
}

function Get-SshLanScanPlan([string[]]$Ips, [object[]]$Ranges) {
    $safe = @($Ranges | Where-Object { $_ -and $_.safe })
    return @(foreach ($ip in $Ips) {
        $isSafe = @($safe | Where-Object { Test-SshLanIpInCidr $ip $_.cidr }).Count -gt 0
        @{ ip = $ip; probePorts = -not $isSafe; pingDelayMs = $(if ($isSafe) { 50 } else { 0 }) }
    })
}

# how long each part of the last scan took, for the measurements in tests\perf
$script:SshLanScanMarks = [ordered]@{}

# ping + common ports + ARP table at once, like a classic IP scanner; devices seen before stay listed as offline
# -Progress is called with rows as they become known (first the machines remembered from earlier scans, then every machine
# that answers), so a window has something to show at once instead of an empty table until the whole sweep is over
function Find-SshLanLanDevices([string]$Range, [scriptblock]$Progress = $null) {
    Initialize-SshLanDial
    $total = [Diagnostics.Stopwatch]::StartNew()
    $marks = $script:SshLanScanMarks; $marks.Clear()
    # name lookups block one pool thread each; the pool only grows by one or two threads a second, so with the default
    # size most names on a busy network were never asked for before the wait ran out
    try { $tw = 0; $ti = 0; [Threading.ThreadPool]::GetMinThreads([ref]$tw, [ref]$ti); if ($tw -lt 320) { [void][Threading.ThreadPool]::SetMinThreads(320, [math]::Max(320, $ti)) } } catch { }
    $ips = @(Get-SshLanScanTargets $Range)
    $inRange = New-Object 'System.Collections.Generic.HashSet[string]' (, [string[]]$ips)
    $plan = @{}
    foreach ($s in Get-SshLanScanPlan $ips (Get-SshLanRangesConfig)) { $plan[$s.ip] = $s }
    $paired = Get-SshLanPairedHosts
    $knownPath = Get-SshLanKnownDevicesPath
    $known = @(Read-SshLanKnownDevices)
    # looked up once per machine: searching the list each time costs machines x machines
    $knownByIp = @{}; $knownByMac = @{}; $knownAt = @{}
    $knownPaired = @($known | Where-Object { $_.PairAlias })
    foreach ($k in $known) {
        if ($k.Ip) { $knownAt[[string]$k.Ip] = @($knownAt[[string]$k.Ip]) + $k }
        if ($k.Ip -and -not $knownByIp.ContainsKey([string]$k.Ip)) { $knownByIp[[string]$k.Ip] = $k }
        if ($k.Mac -and -not $knownByMac.ContainsKey([string]$k.Mac)) { $knownByMac[[string]$k.Mac] = $k }
    }
    # an ssh-config name may listen on a port the sweep does not try (Termux 8021): ask for it too
    $ports = @(@($script:SshLanScanPorts.Keys) + @($paired.Values | ForEach-Object { [int]$_.Port }) | Sort-Object -Unique)
    $live = [ordered]@{}
    # building the early list takes longer the more machines there are: never more than about a sixth of the scan's time
    $told = @{ Clock = [Diagnostics.Stopwatch]::StartNew(); Next = 0 }
    $report = {
        if (-not $Progress -or $told.Clock.ElapsedMilliseconds -lt $told.Next) { return }
        $began = $told.Clock.ElapsedMilliseconds
        $now = New-Object System.Collections.Generic.List[object]
        foreach ($k in $known) {
            if (-not $k.Ip -or $live.Contains([string]$k.Ip) -or -not $inRange.Contains([string]$k.Ip) -or -not (Test-SshLanRecentlySeen ([string]$k.LastSeen))) { continue }
            $now.Add((New-SshLanEarlyRow $k $paired $false))
        }
        foreach ($ip in @($live.Keys)) {
            $k = $knownByIp[[string]$ip]
            $now.Add((New-SshLanEarlyRow $(if ($k) { $k } else { [pscustomobject]@{ Ip = $ip } }) $paired $true))
        }
        try { & $Progress @($now | Sort-Object { ConvertTo-SshLanUInt32 $_.Ip }) } catch { }
        $told.Next = $told.Clock.ElapsedMilliseconds + 5 * ($told.Clock.ElapsedMilliseconds - $began)
    }
    & $report
    # the remembered machines are up: the first one that really answers is shown the moment it does
    $told.Next = 0
    $marks['plan'] = $total.ElapsedMilliseconds

    $sweep = New-Object SshLanSweep (, [int[]](22, 80, 8080))
    $talk = @{ Wait = New-Object System.Collections.Generic.List[object]; Open = New-Object System.Collections.Generic.List[object]; Said = @{} }
    $dns = @{}
    # one machine answered: ask its ports and its name straight away, while the rest of the sweep is still running
    $probe = {
        param($ip)
        if ($dns.ContainsKey($ip)) { return }
        $dns[$ip] = [System.Net.Dns]::GetHostEntryAsync($ip)
        # a safe range (machines on a production line) gets ARP and ping, never a TCP packet
        if (-not $plan[$ip].probePorts) { return }
        $sweep.Machine($ip, $ports)
    }
    $pinged = @{}
    $waiting = New-Object System.Collections.Generic.List[object]
    $collect = {
        $new = 0
        for ($i = $waiting.Count - 1; $i -ge 0; $i--) {
            $w = $waiting[$i]
            if (-not $w.Task.IsCompleted) { continue }
            $waiting.RemoveAt($i)
            if (-not $w.Task.IsFaulted -and "$($w.Task.Result.Status)" -eq 'Success') {
                $pinged[$w.Ip] = $(if ($w.Task.Result.Options) { [int]$w.Task.Result.Options.Ttl } else { 0 })
                $live[$w.Ip] = $true; $new++
                & $probe $w.Ip
            }
            $w.Pinger.Dispose()
        }
        if ($new) { & $report }
        foreach ($j in $sweep.Fresh()) { $talk.Wait.Add($j) }
        Step-SshLanGreetings $talk
    }
    # normal addresses first, all together; safe ones after them, one at a time, never more than 20 a second
    foreach ($ip in @(@($ips | Where-Object { -not $plan[$_].pingDelayMs }) + @($ips | Where-Object { $plan[$_].pingDelayMs }))) {
        if ($plan[$ip].pingDelayMs) { & $collect; Start-Sleep -Milliseconds $plan[$ip].pingDelayMs }
        $pinger = [System.Net.NetworkInformation.Ping]::new()
        $waiting.Add([pscustomobject]@{ Ip = $ip; Pinger = $pinger; Task = $pinger.SendPingAsync($ip, 1200) })
    }
    $marks['sent'] = $total.ElapsedMilliseconds
    $clock = [Diagnostics.Stopwatch]::StartNew()
    & $collect
    # what this PC knows about itself is read while the pings are out
    $own = @{}
    $gateways = @()
    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ("$($nic.OperationalStatus)" -ne 'Up') { continue }
        $np = $nic.GetIPProperties()
        $gateways += @($np.GatewayAddresses | ForEach-Object { $_.Address.ToString() } | Where-Object { $_ -match '^\d+\.' -and $_ -ne '0.0.0.0' })
        if ("$($nic.NetworkInterfaceType)" -eq 'Loopback') { continue }
        $nicMac = ($nic.GetPhysicalAddress().ToString() -replace '(..)(?=.)', '$1-')
        foreach ($a in $np.UnicastAddresses) { if ("$($a.Address.AddressFamily)" -eq 'InterNetwork') { $own[$a.Address.ToString()] = $nicMac } }
    }
    # a temporary extra address (SkipAsSource) is this PC too, but not the address it goes by: no row of its own
    $extra = @(Get-SshLanNet NetIPAddress 'AddressFamily = 2 AND SkipAsSource = TRUE' | Where-Object { "$($_.InterfaceAlias)" -notlike 'Loopback*' } | ForEach-Object { [string]$_.IPAddress })
    while ($waiting.Count -and $clock.ElapsedMilliseconds -lt 1500) { & $collect; if ($waiting.Count) { Start-Sleep -Milliseconds 40 } }
    & $collect
    foreach ($w in $waiting) { $w.Pinger.Dispose() }
    $marks['pinged'] = $total.ElapsedMilliseconds

    # the sweep made Windows ARP every address: a fresh entry means the device is there even if it blocks ping and ports.
    # Only addresses that answered get the port probe: probing all 254 x 24 ports took 40 s of socket set-up alone.
    $macs = @{}
    $arped = @{}
    foreach ($n in @(Get-SshLanNeighbors)) {
        $nip = [string]$n.IPAddress; $state = "$($n.State)"; $ll = [string]$n.LinkLayerAddress
        if (-not $inRange.Contains($nip) -or $state -notin 'Reachable', 'Delay', 'Probe', 'Permanent', 'Stale') { continue }
        if ($ll -notmatch '^[0-9A-F]{2}(-[0-9A-F]{2}){5}$' -or $ll -match '^(00-00-00-00-00-00|FF-FF-FF-FF-FF-FF|01-00-5E)') { continue }
        $macs[$nip] = $ll
        if ($state -ne 'Stale') { $arped[$nip] = $true; $live[$nip] = $true }
    }
    foreach ($ip in $ips) { if ($own.ContainsKey($ip)) { $live[$ip] = $true; $macs[$ip] = $own[$ip] } }
    foreach ($x in $extra) { $live.Remove($x) }
    foreach ($ip in @($live.Keys)) { & $probe $ip }
    & $report
    # NetBIOS goes out with the ports and is read after them; safe ranges get nothing but ARP and ping
    $nb = Start-SshLanNetBiosQuery @($live.Keys | Where-Object { $plan[$_].probePorts })
    $marks['dialled'] = $total.ElapsedMilliseconds
    $clock.Restart()
    while ($clock.ElapsedMilliseconds -lt 1500) {
        $all = $sweep.Wait(25)
        # a port has 1.5 s to answer, counted from when the last one was asked
        if ($sweep.Left) { $clock.Restart() }
        foreach ($j in $sweep.Fresh()) { $talk.Wait.Add($j) }
        Step-SshLanGreetings $talk
        if ($all) { break }
    }

    $open = @{}
    foreach ($j in $sweep.Answered()) {
        if (-not $open.ContainsKey($j.Ip)) { $open[$j.Ip] = New-Object System.Collections.Generic.List[int] }
        $open[$j.Ip].Add($j.Port)
        $live[$j.Ip] = $true
    }
    while ($talk.Open.Count) { Step-SshLanGreetings $talk; if ($talk.Open.Count) { Start-Sleep -Milliseconds 20 } }
    $sweep.Close()
    $marks['ports'] = $total.ElapsedMilliseconds
    $said = $talk.Said
    foreach ($x in $extra) { $live.Remove($x) }
    # the host keys that decide which name belongs to which machine: every machine in one question per port
    $keyProbe = @{}
    if ($paired.Count) {
        foreach ($port in @($paired.Values | ForEach-Object { [int]$_.Port } | Sort-Object -Unique)) {
            $who = @($open.Keys | Where-Object { $open[$_] -contains $port -and -not $own.ContainsKey($_) })
            $got = Get-SshLanRemoteHostKeys $who $port
            foreach ($ip in $live.Keys) { $keyProbe["$ip|$port"] = [string]$got[$ip] }
        }
    }
    $moveProbe = {
        param($addr, $port)
        $k = "$addr|$port"
        if (-not $keyProbe.ContainsKey($k)) { $keyProbe[$k] = Get-SshLanRemoteHostKey $addr $port }
        return $keyProbe[$k]
    }.GetNewClosure()
    $netbios = Read-SshLanNetBiosNames $nb ([int][math]::Max(0, 1200 - $clock.ElapsedMilliseconds))
    $names = [Threading.Tasks.Task[]]@($dns.Values)
    if ($names.Count) { try { [void][Threading.Tasks.Task]::WaitAll($names, [int][math]::Max(0, 2500 - $clock.ElapsedMilliseconds)) } catch { } }
    $marks['names'] = $total.ElapsedMilliseconds

    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($ip in @($live.Keys)) {
        # evidence first: every column says what proved it; nothing proven stays blank instead of guessed
        $proof = New-Object System.Collections.Generic.List[string]
        $seen = @()
        if ($pinged.ContainsKey($ip)) { $seen += 'ping' }
        if ($arped.ContainsKey($ip)) { $seen += 'ARP' }
        $p = if ($open.ContainsKey($ip)) { @($open[$ip] | Sort-Object) } else { @() }
        if ($p) { $seen += 'port ' + ($p -join ',') }
        if ($seen) { $proof.Add('ตอบ: ' + ($seen -join ' + ')) }
        $t = $dns[$ip]
        $name = ''
        $nameFrom = ''
        if ($t -and $t.IsCompleted -and -not $t.IsFaulted -and $t.Result.HostName -ne $ip) { $name = ($t.Result.HostName -split '\.')[0]; $nameFrom = 'DNS'; $proof.Add('ชื่อ: DNS') }
        if (-not $name -and $netbios.ContainsKey($ip)) { $name = $netbios[$ip]; $nameFrom = 'NetBIOS'; $proof.Add('ชื่อ: NetBIOS') }
        $banner = [string]$said["$ip|22"]
        if ($banner) { $proof.Add($banner.Trim()) }
        $os = Get-SshLanOsGuess $banner $p
        if ($os -and -not $banner) { $proof.Add('ระบบ: เดาจากพอร์ต 445/3389') }
        # a machine that told us its OS before (banner while port 22 was open) still is that OS
        $m0 = [string]$macs[$ip]
        $was = if ($m0) { $knownByMac[$m0] } else { $knownByIp[[string]$ip] }
        # Tailscale often omits LAN endpoints: a name the user (or a prior scan) stored still labels the box and merges the tailnet peer by name
        if (-not $name -and $was -and $was.Name) { $name = [string]$was.Name; $nameFrom = 'บันทึกไว้'; $proof.Add("ชื่อ: $name (บันทึกไว้)") }
        if (-not $os -and $was -and $was.Os) { $os = [string]$was.Os; $proof.Add("ระบบ: $os (จากสแกนครั้งก่อน)") }
        foreach ($wp in 80, 8080) { $hint = [string]$said["$ip|$wp"]; if ($hint) { $proof.Add("เว็บ ${wp}: $hint"); break } }
        if ($own.ContainsKey($ip)) { $name = $env:COMPUTERNAME; $nameFrom = 'เครื่องนี้'; $os = 'Windows' }
        $mac = [string]$macs[$ip]
        $note = if ($own.ContainsKey($ip)) { 'เครื่องนี้' } elseif ($gateways -contains $ip) { 'เราเตอร์' } elseif (Test-SshLanRandomMac $mac) { 'MAC สุ่ม (มือถือ?)' } else { '' }
        $cp = $paired[$ip]
        $hit = Resolve-SshLanPair $ip $p $mac $knownPaired $paired
        $pair = if ($hit) { $hit.Pair }
        $movedFrom = ''
        if ($pair -and $hit.Moved) { $movedFrom = [string]$pair.HostName }
        if (-not $pair -and $plan[$ip].probePorts -ne $false) {
            $move = Find-SshLanAliasMove $ip $mac $name $knownPaired $paired $moveProbe
            if ($move) {
                $pair = $move.Pair; $movedFrom = [string]$pair.HostName
                $proof.Add("เจอชื่อ $($pair.Alias): $($move.Why)")
            }
        }
        # a name may follow an address only when the machine behind that address is the same one:
        # the pinned host key decides. No pin yet = pin it now, never move on a mismatch.
        $hostKey = ''
        if ($pair -and $plan[$ip].probePorts -ne $false -and $p -contains $pair.Port) {
            $expected = @($(if ($pair.HostKey) { $pair.HostKey } else { Get-SshLanKnownHostKeys $pair.HostName $pair.Port }) | Where-Object { $_ })
            $now = & $moveProbe $ip $pair.Port
            if ($expected.Count -and $now -and -not ($expected -contains $now)) {
                $proof.Add("ไม่เชื่อมชื่อ $($pair.Alias) กับ ${ip}: host key ไม่ตรงกับตอนจับคู่")
                # the same network card with another identity: that machine was set up again. It keeps its name on the map, shown as
                # not connecting, so the person can say "yes, the same one" there. Any other machine never gets the name
                if ($mac -and $pair.Mac -eq $mac -and $pair.HostName -eq $ip) { $hostKey = $expected[0]; Save-SshLanLink $pair.Alias @{ Ip = $ip; Out = 'hostkey'; In = '' } }
                else { $pair = $null }
                $movedFrom = ''
            } else {
                $hostKey = if ($now) { $now } elseif ($expected.Count) { $expected[0] } else { '' }
                $adopt = [bool]($movedFrom -or -not $pair.Mac -or ($mac -and $pair.Mac -and $pair.Mac -ne $mac))
                if ($adopt) {
                    try {
                        [void](Set-SshLanHostAddress $pair.Alias $ip $mac $hostKey $name)
                        if ($movedFrom) { $proof.Add("$($pair.Alias): $movedFrom → $ip (แก้ ~/.ssh/config แล้ว)") }
                        else { $proof.Add("จำ MAC/host key ของ $($pair.Alias) ไว้แล้ว") }
                    } catch {
                        if ($movedFrom) { $proof.Add("$($pair.Alias): ย้ายจาก $movedFrom แต่แก้ ~/.ssh/config ไม่ได้") }
                    }
                }
            }
        } elseif ($pair) { $hostKey = [string]$pair.HostKey }
        if ($cp -and -not $pair) { $proof.Add("ไม่ใช่ $($cp.Alias): ไม่ตอบ SSH พอร์ต $($cp.Port) หรือ MAC ไม่ตรงกับที่จับคู่ไว้") }
        # a hand-typed name that stayed behind says so here, instead of looking like "the alias is gone"
        if (-not $pair -and $plan[$ip].probePorts -ne $false) {
            $stale = Get-SshLanAliasBlocked $ip $name $paired $moveProbe
            if ($stale) { $proof.Add($stale) }
        }
        $other = if (-not $own.ContainsKey($ip)) { Get-SshLanIpClash $ip $mac @($knownAt[[string]$ip] | Where-Object { $_ }) }
        $clash = if ($other) { Get-SshLanIpClashText $other } else { '' }
        if ($clash) { $proof.Add($clash) }
        $rows.Add([pscustomobject]@{
            Online = $true; Dot = '#4ADE80'; Name = $name; NameFrom = $nameFrom; Ip = $ip; Mac = $mac; Os = $os; Ttl = [int]$pinged[$ip]
            Ports = [int[]]$p; Services = (($p | ForEach-Object { if ($script:SshLanScanPorts[$_]) { $script:SshLanScanPorts[$_] } else { "SSH:$_" } }) -join ', ')
            Alias = $(if ($pair) { $pair.Alias } else { '' }); User = $(if ($pair) { $pair.User } else { '' }); Note = $note
            Evidence = ($proof -join ' | '); Clash = $clash
            HostKey = $hostKey; MovedFrom = $movedFrom
        })
    }
    # push-inventory overlay: agent MAC/hostname beat ARP/DNS when the report is fresh
    [void](Apply-SshLanInventoryToDevices $rows)
    $marks['rows'] = $total.ElapsedMilliseconds
    $seenMacs = @($rows | ForEach-Object { $_.Mac } | Where-Object { $_ })
    foreach ($k in $known) {
        if (-not $k.Ip -or $live.Contains([string]$k.Ip) -or -not $inRange.Contains([string]$k.Ip)) { continue }
        if ($k.Mac -and $seenMacs -contains $k.Mac) { continue }
        # gone for a day = left the network (or DHCP gave it away): no ghost box
        if (-not (Test-SshLanRecentlySeen ([string]$k.LastSeen))) { continue }
        $pair = if ($k.PairAlias) { @($paired.Values | Where-Object { $_.Alias -eq $k.PairAlias })[0] }
        $rows.Add([pscustomobject]@{
            Online = $false; Dot = '#6B7487'; Name = [string]$k.Name; Ip = [string]$k.Ip; Mac = [string]$k.Mac; Os = [string]$k.Os
            Ports = [int[]]@(); Services = ''; Alias = $(if ($pair) { $pair.Alias } else { '' }); User = $(if ($pair) { $pair.User } else { '' }); Note = 'ออฟไลน์'
            Evidence = 'ไม่ตอบรอบนี้ (เคยเห็นในสแกนก่อน)'
            HostKey = [string]$k.HostKey; MovedFrom = [string]$k.MovedFrom
        })
    }

    # remember by MAC (DHCP can move the IP), so Wake-on-LAN still knows a machine that is switched off.
    # the file is read again here: a kind or a Tailscale link set on the map while the sweep ran must not be undone
    Update-SshLanKnownDevices {
        param($known)
        $store = @{}
        foreach ($k in $known) { if ($k.Ip -or $k.Mac) { $store[$(if ($k.Mac) { $k.Mac } else { $k.Ip })] = $k } }
        foreach ($r in $rows) {
            if (-not $r.Online -or $r.Note -eq 'เครื่องนี้') { continue }
            $id = if ($r.Mac) { $r.Mac } else { $r.Ip }
            # a kind the user picked on the map survives every rescan
            # the ssh-config name is kept as PairAlias (bound to this MAC), never as the device's own name
            # Name = last discovered hostname/DNS only. TsPeer = explicit Tailscale link (survives rescan)
            $keptName = if ($r.NameFrom -eq '~/.ssh/config') { '' } elseif ($r.Name) { $r.Name } elseif ($store[$id] -and $store[$id].Name) { [string]$store[$id].Name } else { '' }
            $store[$id] = [pscustomobject]@{
                Ip = $r.Ip; Mac = $r.Mac; Name = $keptName; Os = $r.Os
                Kind = $(if ($store[$id]) { [string]$store[$id].Kind } else { '' })
                TsPeer = $(if ($store[$id] -and $store[$id].TsPeer) { [string]$store[$id].TsPeer } else { '' })
                PairAlias = $(if ($r.Mac) { $r.Alias } else { '' })
                # the machine's identity: its key, not its address. Kept when a sweep could not probe it.
                HostKey = $(if ($r.HostKey) { [string]$r.HostKey } elseif ($store[$id]) { [string]$store[$id].HostKey } else { '' })
                MovedFrom = $(if ($r.MovedFrom) { [string]$r.MovedFrom } elseif ($store[$id]) { [string]$store[$id].MovedFrom } else { '' })
                MovedAt = $(if ($r.MovedFrom) { (Get-Date).ToString('o') } elseif ($store[$id]) { [string]$store[$id].MovedAt } else { '' })
                LastSeen = (Get-Date).ToString('o')
            }
        }
        return @($store.Values)
    }
    $marks['saved'] = $total.ElapsedMilliseconds

    return @($rows | Sort-Object { ConvertTo-SshLanUInt32 $_.Ip })
}

function Show-SshLanScan([string]$Range) {
    foreach ($d in (Find-SshLanLanDevices $Range)) {
        $who = if ($d.Alias) { "ssh $($d.Alias)" } else { '' }
        Write-Host ('{0,-15} {1,-17} {2,-18} {3,-16} {4,-24} {5} {6}' -f $d.Ip, $d.Mac, $d.Name, $d.Os, $d.Services, $d.Note, $who)
        if ($d.Evidence) { Write-Host "    $($d.Evidence)" -ForegroundColor DarkGray }
    }
}

function Send-SshLanWakeOnLan([string]$Mac) {
    $hex = $Mac -replace '[-:.]', ''
    if ($hex -notmatch '^[0-9A-Fa-f]{12}$') { throw "MAC ไม่ถูกต้อง: $Mac" }
    $m = [byte[]]@($hex -split '(..)' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })
    $packet = [byte[]]((, 0xFF * 6) + ($m * 16))
    $targets = @('255.255.255.255')
    $cidr = Get-SshLanLocalCidr
    if ($cidr) {
        $net, $prefix = $cidr.Split('/')
        $targets += ConvertFrom-SshLanUInt32 ((ConvertTo-SshLanUInt32 $net) + [uint32][math]::Pow(2, 32 - [int]$prefix) - 1)
    }
    $u = New-Object System.Net.Sockets.UdpClient
    try {
        $u.EnableBroadcast = $true
        foreach ($t in $targets) { [void]$u.Send($packet, $packet.Length, $t, 9) }
    } finally { $u.Close() }
    Write-Host " [✓] ส่งสัญญาณปลุกไปที่ $Mac แล้ว (เครื่องนั้นต้องเปิด Wake-on-LAN ใน BIOS/การ์ดแลน)"
}

# run one command on a machine over SSH with this PC's key; Target is a Host alias or user@address
function Invoke-SshLanRemote([string]$Target, [string]$Command) {
    if (-not (Test-SshLanTargetText $Target)) { throw "ปลายทางไม่ถูกต้อง: $Target" }
    if (-not $Command.Trim()) { throw 'พิมพ์คำสั่งก่อน' }
    # ssh writes warnings to stderr; under Stop, PowerShell 5.1 would turn each line into a terminating error
    $ErrorActionPreference = 'Continue'
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $opts = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'ServerAliveInterval=5', '-o', 'ServerAliveCountMax=3')
    if ($Target -match '@') {
        $key = Join-Path $env:USERPROFILE ".ssh\$($script:SshLanCfg.identityFile)"
        $opts += @('-o', 'StrictHostKeyChecking=accept-new', '-o', 'IdentitiesOnly=yes', '-i', $key)
    }
    if (-not (Test-Path -LiteralPath $ssh)) { throw 'ไม่พบโปรแกรม ssh ติดตั้ง OpenSSH Client ที่ การตั้งค่า > ระบบ > ฟีเจอร์เสริม' }
    # Windows PowerShell drops the double quotes inside an argument: without this, dir "C:\Program Files" arrives as two folders
    $Command = $Command -replace '(\\*)"', '$1$1\"'
    & $ssh @opts $Target $Command 2>&1 | ForEach-Object { Write-Host "  $_" }
    $code = $LASTEXITCODE
    # 255 is ssh's own: it never got in, or the line was cut. Anything else is the answer of the command itself
    if ($code -eq 255) { throw "เข้า $Target ไม่ได้ หรือการเชื่อมต่อหลุด (ยังไม่ได้จับคู่ หรือเครื่องนั้นปิดอยู่)" }
    if ($code -ne 0) { throw "คำสั่งบน $Target จบด้วยรหัส $code (ดูข้อความด้านบน: คำสั่งผิด หรือต้องใช้สิทธิ์ที่บัญชีนั้นไม่มี)" }
    Write-Host " [✓] รันบน $Target เสร็จ"
}

# walk the path to a machine one layer at a time and stop at the first one that fails, with that layer's own fix
# -Port only changes the reachability check (step 2); the SSH steps after it use 22
function Test-SshLanReach([string]$Ip, [string]$User, [string]$Alias, [int]$Port = 22) {
    if ($Ip -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]*$') { throw "ปลายทางไม่ถูกต้อง: $Ip" }
    if ($User -and -not (Test-SshLanUserName $User)) { throw "ชื่อผู้ใช้ไม่ถูกต้อง: $User" }
    # the answer for callers that act on it (output would be logged as text); global because of GetNewClosure blocks
    $global:SshLanReachOk = $false
    $ping = New-Object System.Net.NetworkInformation.Ping
    try { $ok = "$($ping.Send($Ip, 1000).Status)" -eq 'Success' } catch { $ok = $false } finally { $ping.Dispose() }
    if ($ok) { Write-Host " [✓] 1. ping: ตอบ" } else { Write-Host " [!] 1. ping: ไม่ตอบ (Windows บล็อก ping เป็นค่าเริ่มต้น ไม่ใช่ปัญหาถ้าข้อ 2 ผ่าน)" }

    $state = Get-SshLanPortState $Ip $Port
    $me = Get-SshLanPrimaryLanIp
    if ($state -eq 'refused') {
        Write-Host " [!] 2. พอร์ต ${Port}: เครื่องนั้นปฏิเสธ (ตอบกลับมาว่าไม่รับ)"
        Write-Host "     สาเหตุ: SSH บนเครื่องนั้นไม่ได้รัน หรือไฟร์วอลล์ของเครื่องนั้นไม่อนุญาต IP ของเครื่องนี้ ($me)"
        Write-Host "     ถ้าเพิ่งเปลี่ยน IP เครื่องนี้: เครื่องนั้นอาจอนุญาตแค่ IP เดิม ให้เพิ่ม $me (Linux: sudo ufw allow from $me to any port $Port)"
        return
    }
    if ($state -ne 'open') {
        Write-Host " [!] 2. พอร์ต ${Port}: ไม่มีอะไรตอบ — เครื่องนั้นยังไม่รับ SSH หรือถูกกั้น"
        Write-Host "     แก้: Windows ติดตั้ง OpenSSH Server แล้วกด 'เปิดรับ SSH' ในโปรแกรมนี้ / Linux: sudo apt install openssh-server / macOS: เปิด Remote Login"
        Write-Host "     ถ้าเปิดแล้ว: ไฟร์วอลล์ของเครื่องนั้นทิ้งแพ็กเก็ตเงียบ ๆ หรือเราเตอร์แยกเครื่อง Wi-Fi (AP isolation)"
        # silence on one port could be anything; silence on every port with controls says where to look
        if (Test-SshLanTailscaleAddress $Ip) {
            Write-Host '     ปลายทางนี้เป็นที่อยู่ Tailscale: ตรวจว่าเครื่องนี้และเครื่องนั้นออนไลน์ใน tailnet เดียวกัน (tailscale status) การตรวจวง LAN ใช้กับที่อยู่นี้ไม่ได้'
        } elseif ($Ip -match '^[0-9]{1,3}(\.[0-9]{1,3}){3}$') {
            # the path check is about this LAN (ARP, the router, the other devices here): only for an address on it
            Write-Host '     ตรวจเส้นทางเพิ่ม (เทียบกับเราเตอร์และเครื่องอื่นในวง)...'
            try { Write-SshLanPathVerdict $Ip } catch { Write-Host "     ตรวจเส้นทางไม่สำเร็จ: $($_.Exception.Message)" }
        }
        return
    }
    Write-Host " [✓] 2. พอร์ต ${Port}: เปิด"
    $banner = Get-SshLanSshBanner $Ip
    $os = Get-SshLanOsGuess $banner @(22)
    Write-Host " [✓] 3. แบนเนอร์: $banner ($os)"

    $ErrorActionPreference = 'Continue'
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $probe = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR')
    if (-not $User) { $User = $script:SshLanCfg.serverUser }
    $key = Join-Path $env:USERPROFILE ".ssh\$($script:SshLanCfg.identityFile)"
    $dest = if ($Alias) { $Alias } else { "$User@$Ip" }
    $keyArgs = if ($Alias) { @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=6') } elseif (Test-Path -LiteralPath $key) { $probe + @('-o', 'IdentitiesOnly=yes', '-i', $key) } else { $null }
    if ($keyArgs) {
        [void](Invoke-SshLanNative $ssh ($keyArgs + @($dest, 'exit')) 15000)
        if ($global:SshLanNativeExit -eq 0) { Write-Host " [✓] 4. กุญแจของเครื่องนี้เข้า $dest ได้ — เชื่อถึงกันแล้ว"; $global:SshLanReachOk = $true; return }
    }
    # ask the server which login methods it offers without trying any
    $methods = @(Invoke-SshLanNative $ssh ($probe + @('-o', 'PreferredAuthentications=none', "$User@$Ip", 'exit')) 15000 -WithError) -join "`n"
    $offer = [regex]::Match($methods, 'Permission denied \(([^)]*)\)').Groups[1].Value
    Write-Host " [!] 4. กุญแจของเครื่องนี้ยังเข้า $User@$Ip ไม่ได้ (เครื่องนั้นรับ: $(if ($offer) { $offer } else { 'ไม่ทราบ' }))"
    if ($offer -match 'password') {
        Write-Host "     แก้: กด 'จับคู่' ด้วยชื่อผู้ใช้ $User แล้วใส่รหัสผ่านของเครื่องนั้นครั้งเดียว"
    } elseif ($offer -match 'keyboard-interactive') {
        # keyboard-interactive is offered even when password login is off, so it proves nothing either way
        Write-Host "     ไม่แน่ชัดว่ายังใช้รหัสผ่านได้: ลองกด 'จับคู่' ด้วยชื่อผู้ใช้ $User ก่อน"
        Write-Host "     ถ้าไม่ผ่าน: คัดลอก ~/.ssh/$($script:SshLanCfg.identityFile).pub ของเครื่องนี้ไปเพิ่มบนเครื่องนั้น (เชื่อมเครื่องอื่น > ไม่ใช้รหัสผ่าน)"
    } else {
        Write-Host "     แก้: เครื่องนั้นปิดล็อกอินด้วยรหัสผ่านแล้ว คัดลอก public key ของเครื่องนี้ (~/.ssh/$($script:SshLanCfg.identityFile).pub) ไปเพิ่มบนเครื่องนั้น (เชื่อมเครื่องอื่น > ไม่ใช้รหัสผ่าน)"
        Write-Host "     หรือชื่อผู้ใช้ไม่ถูก: เครื่องนั้นอนุญาตเฉพาะผู้ใช้ใน AllowUsers"
    }
}

function Invoke-SshLanPower([string]$Target, [string]$Os, [switch]$Restart) {
    # Linux and macOS: asked first whether sudo works without a password, then left running on its own, so that the answer comes back
    # before the machine goes down (a cut line used to be reported as a failure)
    $cmd = if ($Os -match '(?i)windows') { if ($Restart) { 'shutdown /r /t 5' } else { 'shutdown /s /t 5' } }
           else {
               $go = "sh -c 'sleep 2; shutdown $(if ($Restart) { '-r' } else { '-h' }) now' >/dev/null 2>&1 &"
               "if [ `$(id -u) = 0 ]; then ($go); else sudo -n true && (sudo -n $go); fi"   # root (Proxmox, a small Debian) may have no sudo
           }
    Invoke-SshLanRemote $Target $cmd
}

# let other machines on the LAN see this one: Private profile, Network Discovery and file/printer sharing (LocalSubnet only)
function Invoke-SshLanDiscoverable {
    Assert-SshLanAdmin
    $ip = Get-SshLanPrimaryLanIp
    if (-not $ip) { throw 'ไม่พบวง LAN ของเครื่องนี้' }
    $idx = (Get-NetIPAddress -AddressFamily IPv4 -IPAddress $ip).InterfaceIndex
    Set-NetConnectionProfile -InterfaceIndex $idx -NetworkCategory Private
    Write-Host " [✓] ตั้งเครือข่ายนี้เป็น Private"
    # group ids, not names: names change with the Windows display language
    foreach ($g in '@FirewallAPI.dll,-32752', '@FirewallAPI.dll,-28502') {
        Get-NetFirewallRule -Group $g -ErrorAction SilentlyContinue | Where-Object { "$($_.Profile)" -match 'Private|Any' } | Enable-NetFirewallRule
    }
    Write-Host " [✓] เปิด Network Discovery, แชร์ไฟล์ และ ping (เฉพาะวง LAN)"
    $failedServices = 0
    foreach ($s in 'FDResPub', 'fdPHost', 'SSDPSRV', 'upnphost') {
        try { Set-Service $s -StartupType Automatic -ErrorAction Stop; Start-Service $s -ErrorAction Stop } catch { $failedServices++; Write-Host " [!] เปิดบริการ $s ไม่ได้: $($_.Exception.Message)" }
    }
    if ($failedServices) { Write-Host " [!] ตั้งได้บางส่วน: บริการค้นหาเครื่องเปิดไม่ครบ ($failedServices ตัว) เครื่องอื่นอาจยังไม่เห็นเครื่องนี้ ($ip)" }
    else { Write-Host " [✓] เครื่องอื่นในวง LAN มองเห็นเครื่องนี้แล้ว ($ip)" }
}

function Show-SshLanMenu {
    Clear-Host
    $server = Test-SshLanIsServer
    $role = if ($server) { 'เครื่องรับ SSH' } else { 'เครื่องที่ใช้เชื่อมต่อ' }
    $adm = if ($server) { if (Test-SshLanAdmin) { 'สิทธิ์ผู้ดูแล' } else { 'ยังไม่ใช่ผู้ดูแล' } } else { 'ไม่ต้องใช้สิทธิ์ผู้ดูแล' }
    Write-Host ''
    Write-Host '  +--------------------------------+' -ForegroundColor Magenta
    Write-Host '  |  SSH ในบ้าน' -ForegroundColor Cyan
    Write-Host "  |  $($env:COMPUTERNAME)  $role" -ForegroundColor White
    Write-Host "  |  $adm" -ForegroundColor DarkGray
    Write-Host '  +--------------------------------+' -ForegroundColor Magenta
    Write-Host ''
    Write-Host '  [1]  จัดการให้ครบ' -ForegroundColor Green
    if ($server) {
        Write-Host '       เปิดรับ, กุญแจเดียว, ปิดรหัสผ่าน' -ForegroundColor DarkGray
        Write-Host '  [2]  ใส่กุญแจบนเครื่องนี้อีกครั้ง (ไม่บังคับ)' -ForegroundColor Yellow
        Write-Host '  [3]  ดูสถานะ' -ForegroundColor Cyan
        Write-Host '  [4]  ถอน' -ForegroundColor Red
    } else {
        Write-Host '       ตั้ง Windows, จัด SSH, ทดสอบเข้าเครื่องรับ SSH' -ForegroundColor DarkGray
        Write-Host '  [2]  ทดสอบเชื่อมต่ออีกครั้ง' -ForegroundColor Cyan
    }
    Write-Host '  [0]  ออก' -ForegroundColor DarkGray
    Write-Host ''
}

function Start-SshLanTui {
    Show-SshLanBoot
    while ($true) {
        Show-SshLanMenu
        Write-Host '  > ' -NoNewline -ForegroundColor Cyan
        $c = Read-Host
        try {
            $server = Test-SshLanIsServer
            switch ($c) {
                '1' { if ($server) { Start-SshLanEnable } else { Repair-ThisClient }; Pause }
                '2' {
                    if ($server) { Invoke-SshLanAddClient }
                    else {
                        Show-SshLanFill -Label 'ทดสอบ'
                        $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
                        if (Test-Path $ssh) { & $ssh -o BatchMode=yes -o ConnectTimeout=8 $script:SshLanCfg.hostAlias hostname }
                    }
                    Pause
                }
                '3' { if ($server) { Get-SshLanStatus; Pause } }
                '4' { if ($server) { Start-SshLanDisable; Pause } }
                '0' { return }
                default { Write-Host '  กดหมายเลขในเมนู' -ForegroundColor Yellow; Start-Sleep -Milliseconds 600 }
            }
        } catch {
            Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
            Pause
        }
    }
}

. (Join-Path $PSScriptRoot 'invite.ps1')
. (Join-Path $PSScriptRoot 'audit-rules.ps1')
. (Join-Path $PSScriptRoot 'audit-collect.ps1')
. (Join-Path $PSScriptRoot 'fleet.ps1')
. (Join-Path $PSScriptRoot 'inventory-agent.ps1')
. (Join-Path $PSScriptRoot 'inventory.ps1')
. (Join-Path $PSScriptRoot 'router.ps1')
. (Join-Path $PSScriptRoot 'audit.ps1')
. (Join-Path $PSScriptRoot 'topology.ps1')
. (Join-Path $PSScriptRoot 'path.ps1')
. (Join-Path $PSScriptRoot 'link.ps1')
. (Join-Path $PSScriptRoot 'map-svg.ps1')
. (Join-Path $PSScriptRoot 'traffic.ps1')
. (Join-Path $PSScriptRoot 'control.ps1')

# --- entry (ข้ามเมื่อ UI dot-source ฟังก์ชันเข้ามา) ---
if ($env:SSH_LAN_UI -ne '1' -and $MyInvocation.InvocationName -ne '.') {
if ($Action) {
    switch ($Action) {
        'help' { Show-SshLanMenu }
        'status' { Get-SshLanStatus }
        'add-client' { Invoke-SshLanAddClient -Path $MyPubKeyPath -Line $MyPubKey }
        'harden' {
            if (-not $Subnet) { throw 'Pass -Subnet, e.g. 192.0.2.0/24' }
            Invoke-SshLanHarden -SubnetIn $Subnet -Path $MyPubKeyPath -Line $MyPubKey
        }
        'remove' { Invoke-SshLanRemove -Uninstall:$UninstallServer }
        'client' { Repair-ThisClient }
        'pair' { if ($Target) { Invoke-SshLanPair -Target $Target -User $AsUser -Alias $Alias -Both:$Both } else { Show-SshLanFoundHosts } }
        'scan' { Show-SshLanScan $Range }
        'discoverable' { Invoke-SshLanDiscoverable }
        'wake' { Send-SshLanWakeOnLan $Mac }
        'run' { Invoke-SshLanRemote $Target $Command }
        'diagnose' { Test-SshLanReach $Target $AsUser $Alias }
        'audit' { Show-SshLanAudit $Range }
        'invite' {
            if ($Usb) {
                $p = New-SshLanJoinPackage $Usb '' -Tailscale:$Tailscale
                Write-Host " [✓] ชุดติดตั้งอยู่ที่ $Usb  รหัสยืนยัน $($p.ConfirmCode)"
                Write-Host '  ที่เครื่องใหม่ ดับเบิลคลิก join.cmd (Linux/macOS: sh join.sh)'
                return
            }
            Assert-SshLanAdmin
            $s = Start-SshLanInviteServer -Minutes $Minutes -Tailscale:$Tailscale
            try {
                Write-Host "  Windows: เปิด $($s.Url)join.cmd บนเครื่องใหม่ แล้วดับเบิลคลิกไฟล์ที่ได้"
                Write-Host "  Linux/macOS: curl -fsS $($s.Url)join.sh | sh"
                Write-Host "  รหัสยืนยัน $($s.ConfirmCode)  ใช้ได้ถึง $($s.Expires.ToString('HH:mm'))  (Ctrl+C เพื่อหยุด)"
                while ((Get-Date) -lt $s.Expires) {
                    $h = $null
                    while ($s.Hellos.TryDequeue([ref]$h)) {
                        try { [void](Complete-SshLanJoin $h -KeyOnly:$KeyOnly) } catch { Write-Host " [!] $($_.Exception.Message)" }
                    }
                    Start-Sleep -Milliseconds 500
                }
            } finally { & $s.Stop }
        }
    }
} else {
    Start-SshLanTui
}
}
