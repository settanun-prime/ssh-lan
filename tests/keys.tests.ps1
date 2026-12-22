. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')
. (Join-Path $TestRoot 'scripts\key-ui.ps1')

# fake key material built at run time: no real key is ever stored in a test
$blob = [Convert]::ToBase64String([byte[]](1..51 | ForEach-Object { 7 }))
$line = "ssh-ed25519 $blob me@box-ssh-lan"

# key exchange: what the dialog accepts from pasted text or a received file
$r = Find-SshLanKeyInText $line
Assert-Equal $r.Line $line 'plain key line accepted'
Assert-Equal $r.Comment 'me@box-ssh-lan' 'comment kept'
Assert-Equal (Find-SshLanKeyInText "hello`r`n$line`r`nbye").Line $line 'key found among other lines, CRLF ok'
Assert-Equal (Find-SshLanKeyInText "ssh-ed25519 $blob").Line "ssh-ed25519 $blob" 'comment is optional'
Assert-Equal (Find-SshLanKeyInText "ssh-ed25519 $blob we!rd`$name").Comment 'we-rd-name' 'odd comment characters are made safe'
Assert-True ((Find-SshLanKeyInText "-----BEGIN OPENSSH PRIVATE KEY-----`nabc`n-----END OPENSSH PRIVATE KEY-----").Error) 'private key refused'
Assert-True ((Find-SshLanKeyInText "$line`n-----BEGIN OPENSSH PRIVATE KEY-----").Error) 'private key refused even next to a public line'
Assert-True ((Find-SshLanKeyInText 'not a key').Error) 'garbage refused'
Assert-True ((Find-SshLanKeyInText 'ssh-ed25519 !!!!').Error) 'bad base64 refused'
Assert-True ((Find-SshLanKeyInText '').Error) 'empty refused'

# target = where to ssh from this PC afterwards
$t = Resolve-SshLanKeyTarget 'amy@10.1.2.3' 'amy@OFFICE-PC-ssh-lan'
Assert-Equal "$($t.User)|$($t.HostName)|$($t.Alias)" 'amy|10.1.2.3|office-pc' 'user, host and alias from the key owner'
Assert-Equal (Resolve-SshLanKeyTarget '10.1.2.3' 'amy@box').User 'amy' 'user falls back to the key comment'
Assert-Equal (Resolve-SshLanKeyTarget '' 'amy@box') $null 'empty target = nothing to set up'
Assert-Throws { Resolve-SshLanKeyTarget '10.1.2.3' '' } 'no user anywhere'
Assert-Throws { Resolve-SshLanKeyTarget 'amy@10.1.2.3; calc' 'amy@box' } 'shell characters refused'

# a PC uses only the key this app made for it, never a cloud/Git key or another machine's
$dir = Join-Path $env:TEMP "sshlan-keys-test-$(Get-Random)"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
try {
    $mine = "me@$($env:COMPUTERNAME)-ssh-lan"
    function New-FakePub([string]$Name, [string]$Comment) { Set-Content -LiteralPath (Join-Path $dir "$Name.pub") -Value "ssh-ed25519 $blob $Comment" -Encoding ascii }
    New-FakePub 'cloudkey' 'aws-deploy'
    New-FakePub 'id_ed25519' "me@$($env:COMPUTERNAME)"
    New-FakePub 'mykey' $mine
    Assert-Equal (Resolve-SshLanIdentityName 'cloudkey' $dir) 'id_ed25519_lan' 'a key owned by someone else is not used'
    Assert-Equal (Resolve-SshLanIdentityName 'id_ed25519' $dir) 'id_ed25519_lan' 'the default Git/cloud key is never used, even with this PC name on it'
    Assert-Equal (Resolve-SshLanIdentityName 'id_rsa' $dir) 'id_ed25519_lan' 'default rsa key never used'
    Assert-Equal (Resolve-SshLanIdentityName 'deploy.pem' $dir) 'id_ed25519_lan' 'pem never used'
    Assert-Equal (Resolve-SshLanIdentityName 'mykey' $dir) 'mykey' 'a key that carries this PC name is kept'
    Assert-Equal (Resolve-SshLanIdentityName 'neverMade' $dir) 'neverMade' 'a name not made yet is fine: it is created for this PC'
    Assert-Equal (Resolve-SshLanIdentityName 'bad name;x' $dir) 'id_ed25519_lan' 'unsafe name replaced'
    New-FakePub 'id_ed25519_lan' 'other@ELSEWHERE'
    Assert-Equal (Resolve-SshLanIdentityName 'cloudkey' $dir) "id_ed25519_lan_$("$env:COMPUTERNAME".ToLower())" 'default name taken by a foreign key: a per-PC name'
    New-FakePub 'id_ed25519_lan' $mine
    Assert-Equal (Resolve-SshLanIdentityName 'cloudkey' $dir) 'id_ed25519_lan' 'the app key from this PC is reused'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

# the sender's bundle: key + "# sshlan user= host= ip=" so the receiver can let it in and ssh back
$b = Find-SshLanKeyInText "$line`n# sshlan user=amy host=OFFICE-PC ip=10.9.8.7"
Assert-Equal "$($b.Meta.User)|$($b.Meta.HostName)|$($b.Meta.Ip)" 'amy|OFFICE-PC|10.9.8.7' 'bundle meta read'
Assert-Equal $b.Line $line 'the key line is unchanged by the meta line'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ip=8.8.8.8").Meta.Ip '' 'a public IP is never accepted (it would open the firewall to the internet)'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ip=10.9.8.999").Meta.Ip '' 'impossible IP dropped'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan user=a;b host=x_y").Meta.User '' 'unsafe user dropped'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan user=a;b host=x_y").Meta.HostName '' 'unsafe host dropped'
Assert-Equal (Find-SshLanKeyInText $line).Meta.Ip '' 'no meta line = no IP'
$mine = New-SshLanKeyBundle $line
$rt = Find-SshLanKeyInText $mine
Assert-Equal $rt.Line $line 'own bundle parses back to the same key'
if ($env:USERNAME -match '^[A-Za-z0-9._-]{1,64}$') { Assert-Equal $rt.Meta.User $env:USERNAME 'own bundle carries this user' }
Assert-Equal (Resolve-SshLanKeyTarget 'amy@10.9.8.7' 'amy@box-ssh-lan' 'BOX-A').Alias 'box-a' 'alias from the host hint'
Assert-Equal (Resolve-SshLanKeyTarget 'amy@10.9.8.7' 'amy@BOX-A-ssh-lan').Alias 'box-a' 'our -ssh-lan tag is not part of the name'

# firewall: let ONE address in, only when not already covered
Assert-True (Test-SshLanIpInCidr '10.9.8.7' '10.9.8.0/24') 'inside /24'
Assert-True (-not (Test-SshLanIpInCidr '10.9.9.7' '10.9.8.0/24')) 'outside /24'
Assert-True (Test-SshLanIpInCidr '10.9.8.7' '10.9.8.7/32') 'exact /32'
Assert-True (Test-SshLanIpInCidr '10.9.8.7' '10.9.8.7') 'bare address'
Assert-True (Test-SshLanIpInCidr '10.9.8.7' '10.9.0.0/255.255.0.0') 'dotted mask'
Assert-True (-not (Test-SshLanIpInCidr '10.9.8.7' 'LocalSubnet')) 'names are not guessed'
Assert-True (Test-SshLanIpInCidr '10.200.1.1' '0.0.0.0/0') '/0 covers everything'
Assert-Equal (Get-SshLanAllowAfterAdd @('10.9.8.0/24') '10.9.8.7') $null 'already covered = no change'
Assert-Equal (@(Get-SshLanAllowAfterAdd @('10.9.8.9/32') '10.9.8.7') -join ',') '10.9.8.9/32,10.9.8.7/32' 'added next to the existing one, nothing widened'
Assert-Equal (@(Get-SshLanAllowAfterAdd @() '10.9.8.7') -join ',') '10.9.8.7/32' 'empty list gets just that address'

# this PC's address changed (router handed out a new one): the old one is reported once, so the person is told
$st = Join-Path $env:TEMP "sshlan-ip-test-$(Get-Random).txt"
try {
    Assert-Equal (Get-SshLanIpChange '10.9.8.42' $st) $null 'first run: nothing to compare with'
    Assert-Equal (Get-SshLanIpChange '10.9.8.42' $st) $null 'same address: no warning'
    Assert-Equal (Get-SshLanIpChange '10.9.8.43' $st) '10.9.8.42' 'changed: the old address is returned'
    Assert-Equal (Get-SshLanIpChange '10.9.8.43' $st) $null 'reported once only'
    Assert-Equal (Get-SshLanIpChange '' $st) $null 'no address: ignored'
    Assert-Equal (Get-Content -LiteralPath $st -TotalCount 1) '10.9.8.43' 'the newest address is what is remembered'
    Set-Content -LiteralPath $st -Value 'garbage' -Encoding ascii
    Assert-Equal (Get-SshLanIpChange '10.9.8.43' $st) $null 'a damaged state file is not an address change'
} finally { Remove-Item -LiteralPath $st -Force -ErrorAction SilentlyContinue }

# the Tailscale address travels in the bundle, validated like the rest
$bt = Find-SshLanKeyInText "$line`n# sshlan user=amy host=OFFICE-PC ip=10.9.8.7 ts=100.64.0.7"
Assert-Equal $bt.Meta.Ts '100.64.0.7' 'a tailnet address is read'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ts=10.9.8.7").Meta.Ts '' 'a LAN address is not accepted as a tailnet address'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ts=8.8.8.8").Meta.Ts '' 'a public address is never accepted'
Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ts=100.64.0.7;calc").Meta.Ts '' 'junk after it is refused'
Assert-Equal (Find-SshLanKeyInText $line).Meta.Ts '' 'no meta line, no tailnet address'

# a pasted line must never make the parser throw, whatever its digits
foreach ($bad in @(('100.64.0.' + [string][char]0x0667), ('100.64.' + '08.7'), '100.64.0.007', '100.64.0.7;calc', 'ts')) {
    $threw = $false
    try { [void](Find-SshLanKeyInText "$line`n# sshlan ts=$bad ip=10.9.8.7") } catch { $threw = $true }
    Assert-True (-not $threw) "a strange ts= value does not throw: $bad"
    Assert-Equal (Find-SshLanKeyInText "$line`n# sshlan ts=$bad ip=10.9.8.7").Meta.Ts '' "and is dropped: $bad"
}
$threw = $false
try { [void](Find-SshLanKeyInText "$line`n# sshlan ip=10.9.8.$([string][char]0x0667)") } catch { $threw = $true }
Assert-True (-not $threw) 'a non-ASCII digit in ip= does not throw either'

# --- account names: what Windows allows, and nothing that would act as an option or a command ---
$thai = [regex]::Unescape('\u0e2a\u0e21\u0e0a\u0e32\u0e22 \u0e43\u0e08\u0e14\u0e35')
foreach ($u in 'somchai', 'John Smith', 'corp\alice', $thai, 'a.b_c-d') { Assert-True (Test-SshLanUserName $u) "an account name: $u" }
foreach ($u in '', ' x', 'x ', '-oProxyCommand=x', 'a;b', 'a"b', "a'b", 'a$b', 'a|b', 'a@b', "a`nb", 'x\y\z') { Assert-True (-not (Test-SshLanUserName $u)) "not an account name: $u" }
Assert-True (Test-SshLanTargetText 'John Smith@192.0.2.5') 'user with a space at an address'
Assert-True (-not (Test-SshLanTargetText '-x@192.0.2.5')) 'no option as a target'
Assert-Equal (Get-SshLanAllowUser 'John Smith') 'john?smith' 'AllowUsers: a space would start the next name'
Assert-Equal (Get-SshLanAllowUser 'Corp\Alice') 'corp?alice' 'AllowUsers: company account'
# a label made from such a name never spoils the key, also when the key was made before
foreach ($label in 'John Smith@PC-ssh-lan', "$thai@PC", 'corp\alice@PC', '') { Assert-True (Test-SshLanPublicKeyLine (ConvertTo-SshLanKeyLine "ssh-ed25519 $blob $label")) "a key labelled '$label' is a key" }
$b2 = Find-SshLanKeyInText "ssh-ed25519 $blob x@y`n# sshlan user=John%20Smith host=PC ip=192.168.1.9"
Assert-Equal $b2.Meta.User 'John Smith' 'a user name with a space comes through the bundle'
Assert-Equal (Find-SshLanKeyInText "ssh-ed25519 $blob x@y`n# sshlan user=a%3Bb host=PC ip=192.168.1.9").Meta.User '' 'one that is no user name does not'
Assert-Equal (Resolve-SshLanKeyTarget 'John Smith@192.168.1.9' '').User 'John Smith' 'and can be typed'
$said = ''
try { Invoke-SshLanPair -Target 'John Smith@127.0.0.9' -Alias 'no good' } catch { $said = $_.Exception.Message }
Assert-True ($said -match 'alias') "pairing by password takes it as well, and only turns the alias down: $said"
