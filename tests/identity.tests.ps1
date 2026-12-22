. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')

# fake key material built at run time: no real key is ever stored in a test
$blob = [Convert]::ToBase64String([byte[]](1..51 | ForEach-Object { 7 }))
$blob2 = [Convert]::ToBase64String([byte[]](1..51 | ForEach-Object { 9 }))
$line = "ssh-ed25519 $blob me@box-ssh-lan"

# identity = the key, so the fingerprint must be the same text ssh-keygen prints
$fp = Get-SshLanKeyFingerprint $line
Assert-True ($fp -match '^SHA256:[A-Za-z0-9+/]{43}$') "fingerprint shape: $fp"
Assert-Equal (Get-SshLanKeyFingerprint "192.0.2.5 $line") $fp 'a known_hosts line gives the same fingerprint'
Assert-Equal (Get-SshLanKeyFingerprint $line) $fp 'stable across calls'
Assert-True ((Get-SshLanKeyFingerprint "ssh-ed25519 $blob2 x") -ne $fp) 'a different key is a different machine'
Assert-Equal (Get-SshLanKeyFingerprint 'garbage') '' 'garbage has no fingerprint'
Assert-Equal (Get-SshLanKeyFingerprint 'ssh-ed25519 !!!!') '' 'bad base64 refused'
Assert-Equal (Get-SshLanKeyFingerprint '') '' 'empty refused'

# the note in ssh config: which machine a name belongs to, survives this app's data folder being cleared
$meta = Format-SshLanHostMeta '02-00-00-00-00-0b' $fp 'BOX-A'
Assert-True ($meta -like '# ssh-lan mac=02-00-00-00-00-0B hostkey=SHA256:* name=BOX-A') "meta line: $meta"
$h = ConvertFrom-SshLanHostMeta "Host prime`r`n  HostName 10.9.8.20`r`n$meta`r`n"
Assert-Equal $h.Mac '02-00-00-00-00-0B' 'mac read back'
Assert-Equal $h.HostKey $fp 'host key read back'
Assert-Equal $h.Name 'BOX-A' 'name read back'
Assert-Equal (Format-SshLanHostMeta 'not-a-mac' 'SHA256:short' 'a b') '# ssh-lan name=a-b' 'unsafe values dropped, safe ones kept'
$bad = ConvertFrom-SshLanHostMeta '# ssh-lan mac=zz hostkey=SHA256:short name=x;y'
Assert-Equal "$($bad.Mac)|$($bad.HostKey)|$($bad.Name)" '||' 'nothing unsafe is trusted'
Assert-Equal (ConvertFrom-SshLanHostMeta 'Host x').Mac '' 'no note = no identity'

# known_hosts: plain entries are read, hashed entries cannot be looked up by name
$kh = Join-Path $env:TEMP "sshlan-kh-$PID"
[IO.File]::WriteAllText($kh, "192.0.2.5 ssh-ed25519 $blob`n[192.0.2.6]:2222 ssh-ed25519 $blob`n|1|abc= ssh-ed25519 $blob`n")
try {
    $k = @(Get-SshLanKnownHostKeys '192.0.2.5' 22 $kh)
    Assert-Equal $k.Count 1 'plain entry found'
    Assert-Equal $k[0] $fp 'its fingerprint is the pinned key'
    Assert-Equal @(Get-SshLanKnownHostKeys '192.0.2.6' 2222 $kh).Count 1 'bracketed host:port found on that port'
    Assert-Equal @(Get-SshLanKnownHostKeys '192.0.2.6' 22 $kh).Count 0 'the same host on another port is another key'
    Assert-Equal @(Get-SshLanKnownHostKeys '192.0.2.99' 22 $kh).Count 0 'unknown host = no pin'
} finally { Remove-Item -LiteralPath $kh -ErrorAction SilentlyContinue }

# a name follows the machine: rewrite its address and note, leave every other host alone
$cfg = Join-Path $env:TEMP "sshlan-id-$PID"
[IO.File]::WriteAllText($cfg, "Host prime`r`n  HostName 10.9.8.20`r`n  User prime`r`n`r`nHost other`r`n  HostName 10.0.0.9`r`n")
try {
    Assert-True (Set-SshLanHostAddress 'prime' '10.9.8.25' '02-00-00-00-00-0B' $fp 'BOX-A' $cfg) 'moved name rewritten'
    $t = [IO.File]::ReadAllText($cfg)
    Assert-True ($t -match '(?m)^Host prime\r?\n\s+HostName 10\.9\.8\.25') "new address written: $t"
    Assert-True ($t -match "hostkey=$([regex]::Escape($fp))") 'the note pins the key'
    Assert-True ($t -match '(?m)^\s+HostName 10\.0\.0\.9') 'other host untouched'
    [void](Set-SshLanHostAddress 'prime' '10.9.8.26' '02-00-00-00-00-0B' $fp 'BOX-A' $cfg)
    $t2 = [IO.File]::ReadAllText($cfg)
    Assert-Equal ([regex]::Matches($t2, '# ssh-lan').Count) 1 'one note only, never a second one'
    Assert-True ($t2 -match '(?m)^\s+HostName 10\.9\.8\.26') 'second move also written'
    Assert-Equal (Set-SshLanHostAddress 'ghost' '203.0.113.9' '' '' '' $cfg) $false 'unknown name changes nothing'
} finally { Remove-Item -LiteralPath $cfg, "$cfg.*" -ErrorAction SilentlyContinue }

# which existing name belongs to the machine seen at an address (proof before moving)
function New-Pair([string]$Alias, [string]$HostName, [string]$Mac, [string]$Key) {
    [pscustomobject]@{ Alias = $Alias; HostName = $HostName; Port = 22; Mac = $Mac; HostKey = $Key; User = 'u' }
}
function Test-Move($Pair, [string]$Mac, [string]$Name, [object[]]$Known = @(), [string]$ProbeKey = '', [bool]$OldAlive = $false) {
    $paired = @{ $Pair.HostName = $Pair }
    $probe = { param($a, $p) $ProbeKey }.GetNewClosure()
    $alive = { param($a, $p) $OldAlive }.GetNewClosure()
    $pin = { param($h, $p) '' }
    return (Find-SshLanAliasMove '10.9.8.25' $Mac $Name $Known $paired $probe $alive $pin)
}
$byMac = Test-Move (New-Pair 'prime' '10.9.8.20' '02-00-00-00-00-0B' '') '02-00-00-00-00-0B' 'x'
Assert-Equal $byMac.Pair.Alias 'prime' 'the note MAC alone is proof'
Assert-Equal $byMac.Verified $true 'mac proof is verified'
$byKey = Test-Move (New-Pair 'prime' '10.9.8.20' '' $fp) '02-00-00-00-00-0B' 'prime' @() $fp
Assert-Equal $byKey.Pair.Alias 'prime' 'the pinned host key is proof even when the name changed'
Assert-Equal $byKey.Verified $true 'key proof is verified'
$byName = Test-Move (New-Pair 'prime' '10.9.8.20' '' '') '02-00-00-00-00-0B' 'prime' @() '' $false
Assert-Equal $byName.Pair.Alias 'prime' 'name hint adopted when no pin exists'
Assert-Equal $byName.Verified $false 'name hint is not claimed as proof'
Assert-Equal (Test-Move (New-Pair 'prime' '10.9.8.20' '' '') '02-00-00-00-00-0B' 'prime' @() '' $true) $null 'old address still answers: no move'
Assert-Equal (Test-Move (New-Pair 'prime' '10.9.8.20' '' $fp) '02-00-00-00-00-0B' 'BOX-A' @() (Get-SshLanKeyFingerprint "ssh-ed25519 $blob2 x")) $null 'different key at that address: never move'
Assert-Equal (Test-Move (New-Pair 'prime' '10.9.8.20' '' '') '02-00-00-00-00-0B' 'OTHER' @() '' $false) $null 'a different name is not adopted'
$held = @([pscustomobject]@{ Alias = 'prime'; Mac = 'AA-BB-CC-DD-EE-01'; PairAlias = 'prime'; LastSeen = (Get-Date).ToString('o') })
Assert-Equal (Test-Move (New-Pair 'prime' '10.9.8.20' '') '02-00-00-00-00-0B' 'prime' $held '' $false) $null 'a name already following another MAC is never stolen'
# a laptop: one MAC for the cable, another for Wi-Fi
$card = New-Pair 'prime' '10.9.8.20' '02-00-00-00-00-0A' $fp
Assert-Equal (Test-Move $card '02-00-00-00-00-0B' 'x' $held $fp $false).Pair.Alias 'prime' 'another card of the same machine, proven by its host key: the name goes along'
Assert-Equal (Test-Move $card '02-00-00-00-00-0B' 'x' @() $fp $true) $null 'the old address still answers: it stays there'
Assert-Equal (Test-Move $card '02-00-00-00-00-0B' 'prime' @() 'SHA256:other' $false) $null 'another identity: never'
Assert-Equal (Test-SshLanSameName 'box-a' 'BOX-A') $true 'case does not matter'
Assert-Equal (Test-SshLanSameName 'box-a' 'BOX-A.local') $true 'mdns suffix ignored'
Assert-Equal (Test-SshLanSameName 'office-pc' 'OFFICE-PC') $true 'dash names match'
Assert-Equal (Test-SshLanSameName 'box-a' 'BOX-B') $false 'different machine names do not match'

# mDNS: one A query out, an answer parsed back, so a name still resolves after DHCP moves a machine
$q = New-SshLanMdnsQuery 'box.local'
Assert-True ($q.Length -gt 12) 'query has a body'
Assert-Equal $q[4] 0 'query id high byte'
Assert-Equal $q[5] 1 'one question'
Assert-Equal $q[$q.Length - 4] 0 'type A'
Assert-Equal $q[$q.Length - 1] 1 'class IN'
$resp = New-Object System.Collections.Generic.List[byte]
$resp.AddRange([byte[]]$q)
$resp[2] = 0x84; $resp[3] = 0x00
$resp[6] = 0; $resp[7] = 1
$resp.AddRange([byte[]](0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 120, 0, 4, 192, 0, 2, 7))
$rec = @(ConvertFrom-SshLanMdns $resp.ToArray())
Assert-Equal $rec.Count 1 'one answer parsed'
Assert-Equal $rec[0].Name 'box.local' 'compressed name resolved'
Assert-Equal $rec[0].Type 1 'A record'
Assert-Equal $rec[0].Address '192.0.2.7' 'address read'
Assert-Equal @(ConvertFrom-SshLanMdns ([byte[]](1, 2, 3))).Count 0 'short packet is not trusted'

# --- resolving at connect time: the pinned key decides, and a pin that matches nowhere stops instead of guessing ---
# stand-ins: no network and no ssh-keyscan, so this stays a pure test
function Get-SshLanNeighborByMac([string]$Mac) { [string]$script:arpIp }
function Get-SshLanPortState([string]$Ip, [int]$Port) { 'open' }
function Get-SshLanRemoteHostKey([string]$Ip, [int]$Port = 22) { [string]$script:probeKeys[$Ip] }
function Resolve-SshLanName([string]$Name) { '' }
$script:arpIp = ''
$script:probeKeys = @{}
$other = Get-SshLanKeyFingerprint "ssh-ed25519 $blob2 x"

$t = Resolve-SshLanTarget '' '' 'BOX-A' '10.9.8.20'
Assert-Equal "$($t.Ip)|$($t.Verified)" '10.9.8.20|False' 'no pin: the last address that answers'
$script:probeKeys = @{ '10.9.8.20' = $fp }
$t = Resolve-SshLanTarget '' '' 'BOX-A' '10.9.8.20' 22 $fp
Assert-Equal "$($t.Ip)|$($t.Verified)" '10.9.8.20|True' 'the pin matches: verified'
$script:probeKeys = @{ '10.9.8.20' = $other }
$t = Resolve-SshLanTarget '' '' 'BOX-A' '10.9.8.20' 22 $fp
Assert-Equal $t.Ip '' 'pin matched nowhere: no address is offered'
Assert-True ([bool]$t.Why) 'and it says why instead of moving quietly'
$script:arpIp = '10.9.8.25'
$script:probeKeys = @{ '10.9.8.25' = $other }
$t = Resolve-SshLanTarget '' '02-00-00-00-00-0B' 'BOX-A' '10.9.8.20' 22 $fp
Assert-Equal "$($t.Ip)|$($t.Verified)" '10.9.8.25|True' 'the same MAC at a new address is the same machine (key reinstalled)'
Assert-True ([bool]$t.Why) 'the changed key is reported, not hidden'
$script:arpIp = ''
$script:probeKeys = @{}
Assert-Equal (Resolve-SshLanTarget '' '' 'BOX-A' '').Ip '' 'nothing to try: no address'

# --- reading a host key: a native program's stderr must never become an error ---
# ssh-keyscan prints its banner on stderr on every call; PowerShell 5.1 turns that into a terminating
# NativeCommandError even with 2>$null, which silently emptied every host key this app asked for
$nat = Invoke-SshLanNative $env:ComSpec @('/c', 'echo out-line & echo err-line 1>&2')
Assert-Equal (($nat -join '|').Trim()) 'out-line' 'stdout is read, stderr is ignored'
$old = $ErrorActionPreference
$ErrorActionPreference = 'Stop'
try {
    Assert-Equal @(Invoke-SshLanNative $env:ComSpec @('/c', 'echo only-stderr 1>&2')).Count 0 'stderr only: nothing returned, and no terminating error under Stop'
    Assert-Equal @(Invoke-SshLanNative (Join-Path $env:TEMP 'no-such-exe-sshlan.exe') @('x')).Count 0 'a missing exe is an empty answer, not a failure'
} finally { $ErrorActionPreference = $old }

# the exit code must be readable from inside a GetNewClosure block: key exchange checks it there, and $script: in a
# closure answers with the value it had when the closure was made — a stale 0, which would call a failed login a success
$natClosed = { [void](Invoke-SshLanNative $env:ComSpec @('/c', 'exit 3')); $global:SshLanNativeExit }.GetNewClosure()
Assert-Equal (& $natClosed) 3 'inside a closure the exit code is the real one, not a stale 0'
Assert-Equal @(Invoke-SshLanNative $env:ComSpec @('/c', 'echo kept & exit 0')).Count 1 'output still arrives alongside the exit code'
Assert-Equal $global:SshLanNativeExit 0 'the last exit code is readable after the call'
# sshd explains a bad config on stderr, so the message a caller throws must be stderr, not an empty string
$errAns = (@(Invoke-SshLanNative $env:ComSpec @('/c', 'echo bad-config 1>&2 & exit 2') 8000 -WithError) -join "`n")
Assert-True ($errAns -match 'bad-config') 'stderr is the answer when the caller asks for it'
Assert-Equal $global:SshLanNativeExit 2 'a failing probe keeps its real exit code'

# --- a name that looks like this machine but whose pinned key says otherwise is reported, not moved ---
$blockedPair = @{ '10.9.8.20' = (New-Pair 'box-a' '10.9.8.20' '' '') }
$pinKey = { param($h, $p) 'SHA256:' + ('A' * 43) }
$otherKey = { param($a, $p) 'SHA256:' + ('B' * 43) }
$sameKey = { param($a, $p) 'SHA256:' + ('A' * 43) }
$stale = Get-SshLanAliasBlocked '10.9.8.25' 'BOX-A' $blockedPair $otherKey $pinKey
Assert-True ([bool]$stale) 'same name, different key: reported'
Assert-True ($stale -match 'box-a') 'the alias is named'
Assert-Equal (Get-SshLanAliasBlocked '10.9.8.25' 'BOX-A' $blockedPair $sameKey $pinKey) '' 'key matches: nothing to report'
Assert-Equal (Get-SshLanAliasBlocked '10.9.8.25' 'OTHER' $blockedPair $otherKey $pinKey) '' 'a different machine name is not ours to mention'
Assert-Equal (Get-SshLanAliasBlocked '10.9.8.20' 'BOX-A' $blockedPair $otherKey $pinKey) '' 'this is the name own address: not stale'
Assert-Equal (Get-SshLanAliasBlocked '10.9.8.25' 'BOX-A' @{} $otherKey $pinKey) '' 'no paired names: nothing to say'
Assert-Equal (Get-SshLanAliasBlocked '10.9.8.25' '' $blockedPair $otherKey $pinKey) '' 'no name from the LAN: cannot compare'

# a name that starts the same as another is a different machine: moving one never touches the other
$cfg2 = Join-Path $env:TEMP "sshlan-prefix-$PID"
[IO.File]::WriteAllText($cfg2, "Host prime`r`n  HostName 10.9.8.20`r`n`r`nHost prime-2`r`n  HostName 10.9.8.30`r`n")
try {
    Assert-True (Set-SshLanHostAddress 'prime' '10.9.8.25' '' '' '' $cfg2) 'moved'
    $t2 = [IO.File]::ReadAllText($cfg2)
    Assert-True ($t2 -match '(?m)^Host prime\r?\n\s+HostName 10\.9\.8\.25') 'the exact name moved'
    Assert-True ($t2 -match '(?m)^\s+HostName 10\.9\.8\.30') 'prime-2 left alone'
} finally { Remove-Item -LiteralPath $cfg2, "$cfg2.*" -ErrorAction SilentlyContinue }
