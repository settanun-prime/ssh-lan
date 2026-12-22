function Get-SshLanDataDirectory {
    if ($env:SSH_LAN_DATA_DIR) { return [IO.Path]::GetFullPath($env:SSH_LAN_DATA_DIR) }
    return Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Ssh-Lan-Prime-Studio'
}

function Get-SshLanPackageRoot {
    # scripts\ssh-lan-common.ps1 → package root
    return (Split-Path -Parent $PSScriptRoot)
}

function Get-SshLanConfigPath {
    Join-Path (Get-SshLanDataDirectory) 'config.json'
}

# UTF-8 text in and out of the data folder. The window, its background work and a second copy of the app use the same files:
# a write goes to a temporary file and is swapped in, so a reader never sees half a file; a file in use is tried again
function Read-SshLanText([string]$Path) {
    for ($i = 0; ; $i++) {
        try {
            $s = [IO.File]::Open($Path, 'Open', 'Read', [IO.FileShare]'ReadWrite, Delete')
            try { return (New-Object IO.StreamReader($s, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $s.Dispose() }
        } catch [IO.FileNotFoundException] { throw } catch { if ($i -ge 20) { throw }; Start-Sleep -Milliseconds 25 }
    }
}

function Write-SshLanText([string]$Path, [string]$Text) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($tmp, $Text, (New-Object Text.UTF8Encoding $true))
    try {
        for ($i = 0; ; $i++) {
            try {
                if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
                return
            } catch { if ($i -ge 20) { throw }; Start-Sleep -Milliseconds 25 }
        }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}

function Initialize-SshLanDataDirectory {
    $dir = Get-SshLanDataDirectory
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    return $dir
}

# The app signs in with ONE key it made for this PC. A configured name that points at someone else's key
# (the default Git/cloud key, a .pem, or a key whose owner is another computer) is never used: pairing hands this
# key out and trusts keys it receives, so it must belong to this machine only.
function Resolve-SshLanIdentityName([string]$Name, [string]$SshDir = (Join-Path $env:USERPROFILE '.ssh')) {
    $own = "id_ed25519_lan_$("$env:COMPUTERNAME".ToLower())"
    $isMine = {
        param($n)
        if ($n -notmatch '^[A-Za-z0-9._-]+$' -or $n -match '^id_(ed25519|rsa|ecdsa|dsa)$' -or $n -match '\.(pem|key|ppk)$') { return $false }
        $pub = Join-Path $SshDir "$n.pub"
        $priv = Join-Path $SshDir $n
        # not made yet: it will be created for this PC
        if (-not (Test-Path -LiteralPath $pub) -and -not (Test-Path -LiteralPath $priv)) { return $true }
        if (-not (Test-Path -LiteralPath $pub)) { return $false }
        $line = "$(Get-Content -LiteralPath $pub -TotalCount 1 -ErrorAction SilentlyContinue)"
        return [bool]($line -match [regex]::Escape("$env:COMPUTERNAME"))
    }
    foreach ($n in @($Name, 'id_ed25519_lan', $own)) { if ($n -and (& $isMine $n)) { return $n } }
    return $own
}

function Get-SshLanSettings {
    $defaults = [ordered]@{
        hostAlias      = 'ssh-lan'
        identityFile   = 'id_ed25519_lan'
        serverUser     = $env:USERNAME
        serverHost     = ''
        serverIpSearch = @()
    }
    Initialize-SshLanDataDirectory | Out-Null
    $path = Get-SshLanConfigPath
    if (-not (Test-Path -LiteralPath $path)) {
        # two parts of the app may start at once on a new PC: whoever writes the first file, both get the same settings
        try { Write-SshLanText $path ($defaults | ConvertTo-Json -Depth 4) } catch { }
        $defaults.identityFile = Resolve-SshLanIdentityName ([string]$defaults.identityFile)
        return [pscustomobject]$defaults
    }
    try {
        $saved = Read-SshLanText $path | ConvertFrom-Json
        foreach ($key in $defaults.Keys) {
            if ($null -eq $saved.$key) {
                Add-Member -InputObject $saved -NotePropertyName $key -NotePropertyValue $defaults[$key] -Force
            }
        }
        $saved.identityFile = Resolve-SshLanIdentityName ([string]$saved.identityFile)
        return $saved
    } catch {
        return [pscustomobject]$defaults
    }
}

function Get-SshLanMainScript {
    Join-Path $PSScriptRoot 'ssh-lan\ssh-lan.ps1'
}

function Start-SshLanPowerShell {
    param(
        [string[]]$ArgumentList,
        [switch]$Elevated,
        [switch]$Wait
    )
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass') + $ArgumentList
    if ($Elevated) {
        $proc = Start-Process -FilePath $exe -Verb RunAs -ArgumentList $args -PassThru -Wait:$(if ($Wait) { $true } else { $false })
        return $proc
    }
    return Start-Process -FilePath $exe -ArgumentList $args -PassThru -Wait:$(if ($Wait) { $true } else { $false })
}

function Get-SshLanVersion {
    $file = Join-Path (Get-SshLanPackageRoot) 'VERSION'
    if (-not (Test-Path -LiteralPath $file)) { return 'dev' }
    # empty or locked for a moment while a new build is being copied in: no answer, not an error
    try { return "$(Get-Content -LiteralPath $file -TotalCount 1 -ErrorAction Stop)".Trim() } catch { return '' }
}

# RFC 1918 ranges: 10.x, 172.16-31.x, 192.168.x
function Test-SshLanPrivateIp([string]$Ip) {
    return [bool]($Ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)')
}

# network address of an IPv4 address and prefix length, as CIDR
function ConvertTo-SshLanCidr([string]$Ip, [int]$Prefix) {
    $b = [Net.IPAddress]::Parse($Ip).GetAddressBytes()
    [Array]::Reverse($b)
    $mask = [uint32](([uint64]4294967295 -shl (32 - $Prefix)) -band [uint64]4294967295)
    $net = [BitConverter]::GetBytes([uint32]([BitConverter]::ToUInt32($b, 0) -band $mask))
    [Array]::Reverse($net)
    return "$(([Net.IPAddress]::new($net)).IPAddressToString)/$Prefix"
}

# This PC's LAN address as last seen. Other machines save it (ssh config, known hosts, firewall lists), so when
# the router hands out a new one they can no longer reach this PC. Returns the OLD address when it changed, else $null.
function Get-SshLanIpChange([string]$Current, [string]$StatePath = '') {
    if ($Current -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $null }
    if (-not $StatePath) { $StatePath = Join-Path (Get-SshLanDataDirectory) 'lan-ip.txt' }
    $old = ''
    try { if (Test-Path -LiteralPath $StatePath) { $old = "$(Get-Content -LiteralPath $StatePath -TotalCount 1)".Trim() } } catch { }
    try {
        $dir = Split-Path -Parent $StatePath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if ($old -ne $Current) { Set-Content -LiteralPath $StatePath -Value $Current -Encoding ascii }
    } catch { }
    if ($old -match '^\d{1,3}(\.\d{1,3}){3}$' -and $old -ne $Current) { return $old }
    return $null
}

function Get-SshLanLocalCidr {
    $ip = Get-SshLanPrimaryLanIp
    if (-not $ip) { return $null }
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        foreach ($a in $nic.GetIPProperties().UnicastAddresses) { if ($a.Address.ToString() -eq $ip) { return ConvertTo-SshLanCidr $ip $a.PrefixLength } }
    }
}

# "50" or "192.168.1.50" -> a full address on this PC's LAN; refuses the router, the network and broadcast addresses, other subnets
function Resolve-SshLanLanIp([string]$Ip, [string]$Current, [int]$Prefix, [string]$Gateway) {
    $Ip = "$Ip".Trim()
    if ($Ip -match '^\d{1,3}$') { $Ip = (($Current -split '\.')[0..2] -join '.') + ".$Ip" }
    $addr = $null
    if ($Ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or -not [Net.IPAddress]::TryParse($Ip, [ref]$addr)) { throw "รูปแบบเลข IP ไม่ถูกต้อง: $Ip" }
    $toInt = { param($a) $b = ([Net.IPAddress]$a).GetAddressBytes(); [Array]::Reverse($b); [BitConverter]::ToUInt32($b, 0) }
    $all = [uint64]4294967295
    $mask = [uint32](($all -shl (32 - $Prefix)) -band $all)
    $hostMask = [uint32]($all - $mask)
    if (((& $toInt $Ip) -band $mask) -ne ((& $toInt $Current) -band $mask)) { throw "$Ip ไม่อยู่ในวง LAN เดียวกับเครื่องนี้ ($Current/$Prefix)" }
    $h = (& $toInt $Ip) -band $hostMask
    if ($h -eq 0 -or $h -eq $hostMask) { throw "$Ip เป็นเลขของวง LAN เอง (ใช้ไม่ได้)" }
    if ($Ip -eq $Gateway) { throw "$Ip เป็นเลขของเราเตอร์" }
    return $Ip
}

# the fixed address plus temporary extra addresses that only answer (machines that still dial an old address keep working)
function Get-SshLanIpPlan([string]$New, [string[]]$Extra, [string]$Current, [int]$Prefix, [string]$Gateway) {
    $primary = Resolve-SshLanLanIp $New $Current $Prefix $Gateway
    $extras = New-Object System.Collections.Generic.List[string]
    foreach ($e in @($Extra | Where-Object { "$_".Trim() })) {
        $ip = Resolve-SshLanLanIp $e $Current $Prefix $Gateway
        if ($ip -ne $primary -and -not $extras.Contains($ip)) { $extras.Add($ip) }
    }
    return @{ Primary = $primary; Extras = $extras.ToArray() }
}

# "this PC" on the LAN: never a temporary extra address (SkipAsSource) when the card has a real one, and a LAN card before virtual ones
function Select-SshLanPrimaryIp([object[]]$Candidates) {
    $c = @($Candidates | Where-Object { $_ })
    if (-not $c) { return $null }
    # virtual cards often keep a generic name ("Ethernet 5" = VirtualBox Host-Only), so the description is checked too
    $virtual = 'vEthernet|WSL|Hyper-V|VirtualBox|VMware|VMnet|Host-Only|Tailscale|Bluetooth|Npcap|TAP-|Wintun|OpenVPN|Virtual'
    $lanCard = { param($x) "$($x.InterfaceAlias)" -match 'Ethernet|Wi-Fi|WiFi|อีเทอร์|以太' -and "$($x.InterfaceAlias) $($x.Description)" -notmatch $virtual }
    foreach ($pick in @(
            # the card the router actually serves (has a default gateway) wins
            { param($x) (& $lanCard $x) -and -not $x.SkipAsSource -and $x.HasGateway },
            { param($x) (& $lanCard $x) -and -not $x.SkipAsSource },
            { param($x) -not $x.SkipAsSource -and "$($x.InterfaceAlias) $($x.Description)" -notmatch $virtual },
            # a virtual switch that has taken over the real card (Hyper-V "External") is the one the router serves
            { param($x) -not $x.SkipAsSource -and $x.HasGateway },
            { param($x) & $lanCard $x },
            { param($x) $true })) {
        $hit = @($c | Where-Object { & $pick $_ })[0]
        if ($hit) { return [string]$hit.IPAddress }
    }
}

# temporary extra addresses on this PC (added with SkipAsSource by set-lan-ip.ps1 -Extra)
function Get-SshLanExtraIps {
    return @(Get-SshLanNet NetIPAddress 'AddressFamily = 2 AND SkipAsSource = TRUE' | Where-Object { Test-SshLanPrivateIp $_.IPAddress } | ForEach-Object { [string]$_.IPAddress })
}

# What Get-NetIPAddress, Get-NetNeighbor, Get-NetRoute and Get-NetFirewallRule answer, asked of the same part of Windows directly. Those commands
# come in modules that use 70 to 150 MB of memory once while they load, in every worker again, and each time that is tidied up the whole
# program stands still: 0.1 to 0.27 s, ten times in the first seconds after the start (measured)
function Get-SshLanNet([string]$Class, [string]$Where = 'AddressFamily = 2') {
    return @(Get-CimInstance -Namespace root/StandardCimv2 -ClassName "MSFT_$Class" -Filter $Where -ErrorAction SilentlyContinue)
}
# Windows' neighbour table, with the names its command gives the states
function Get-SshLanNeighbors {
    $states = 'Unreachable', 'Incomplete', 'Probe', 'Delay', 'Stale', 'Reachable', 'Permanent'
    return @(foreach ($n in Get-SshLanNet NetNeighbor) { [pscustomobject]@{ IPAddress = [string]$n.IPAddress; LinkLayerAddress = [string]$n.LinkLayerAddress; State = [string]$states[[int]$n.State] } })
}
# who a firewall rule lets in; $null when there is no such rule
function Get-SshLanRuleFrom([string]$Name) {
    $rule = @(Get-SshLanNet NetFirewallRule "InstanceID = '$Name'")[0]
    if (-not $rule) { return $null }
    return , @(Get-CimAssociatedInstance -InputObject $rule -ResultClassName MSFT_NetAddressFilter -ErrorAction SilentlyContinue | ForEach-Object { $_.RemoteAddress } | ForEach-Object { "$_" })
}

# the address other machines on the home LAN see this PC at. Here and not in ssh-lan.ps1, because set-lan-ip.ps1 runs on its own
function Get-SshLanPrimaryLanIp {
    $cands = New-Object System.Collections.Generic.List[object]
    $perNic = @{}
    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
        if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
        $props = $nic.GetIPProperties()
        $hasGw = [bool]@($props.GatewayAddresses | Where-Object {
                $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $_.Address.ToString() -ne '0.0.0.0' }).Count
        foreach ($addr in $props.UnicastAddresses) {
            if ($addr.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
            $ip = $addr.Address.ToString()
            if ((Test-SshLanPrivateIp $ip) -and $ip -notmatch '^169\.254\.') {
                $cands.Add([pscustomobject]@{ IPAddress = $ip; InterfaceAlias = $nic.Name; Description = $nic.Description; HasGateway = $hasGw; SkipAsSource = $false })
                $perNic[$nic.Name] = 1 + [int]$perNic[$nic.Name]
            }
        }
    }
    # an extra address only exists beside a real one on the same card, so a PC without two on one card skips the slow question
    if (@($perNic.Values | Where-Object { $_ -gt 1 }).Count) {
        $skip = @(Get-SshLanExtraIps)
        foreach ($c in $cands) { $c.SkipAsSource = $skip -contains $c.IPAddress }
    }
    return Select-SshLanPrimaryIp $cands.ToArray()
}

# an account name on Windows, Linux or macOS. Windows allows spaces and Thai letters, and a company account comes with its domain in
# front (DOMAIN\name). It never starts like an option of ssh, and holds nothing a shell would act on
$script:SshLanUserRx = '(?:[A-Za-z0-9][A-Za-z0-9.-]{0,62}\\)?[\p{L}\p{M}\p{Nd}_][\p{L}\p{M}\p{Nd}._ -]{0,63}(?<! )'
function Test-SshLanUserName([string]$User) { return [bool]($User -match "^(?:$($script:SshLanUserRx))$") }
# user@machine, or a machine alone
function Test-SshLanTargetText([string]$Text) { return [bool]($Text -match "^(?:$($script:SshLanUserRx)@)?[A-Za-z0-9][A-Za-z0-9.-]*$") }

# the name other machines log in to this PC with: a company account needs its domain, one of this PC only does not
function Get-SshLanLoginName {
    $dom, $name = ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -split '\\', 2
    if ($name -and $dom -ne $env:COMPUTERNAME -and (Test-SshLanUserName "$dom\$name")) { return "$dom\$name".ToLowerInvariant() }
    return $env:USERNAME
}
