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
Assert-Equal "$($t.User)|$($t.HostName)|$($t.Alias)" 'amy|10.1.2.3|office-pc-ssh-lan' 'user, host and alias from the key owner'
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
