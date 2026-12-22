. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')

# what the app writes into files the person also edits: ~/.ssh/config, authorized_keys and its own lists
$box = Join-Path $env:TEMP "sshlan-files-$(Get-Random)"
New-Item -ItemType Directory -Force -Path (Join-Path $box '.ssh') | Out-Null
$was = $env:USERPROFILE; $wasData = $env:SSH_LAN_DATA_DIR
$env:USERPROFILE = $box; $env:SSH_LAN_DATA_DIR = Join-Path $box 'data'
$cfg = Join-Path $box '.ssh\config'
$pinA = 'SHA256:' + ('A' * 43); $pinB = 'SHA256:' + ('B' * 43)
function Config { [IO.File]::ReadAllText($cfg) }
try {
    # --- ~/.ssh/config: only this machine's own lines change ---
    [IO.File]::WriteAllText($cfg, "# mine`r`nHost box`r`n  HostName 192.0.2.10`r`n  User old`r`n  Port 2222`r`n  ForwardAgent yes`r`n`r`nHost box-2`r`n  HostName 192.0.2.11`r`n`r`nMatch host work`r`n  User me`r`n")
    Add-SshLanHostEntry 'box' '192.0.2.20' 'amy' 'C:\k\id_ed25519_lan' '' $pinA 'box'
    $t = Config
    $own = (Find-SshLanHostBlock $t 'box').Value
    Assert-True ($own -match 'HostName 192\.0\.2\.20' -and $own -match 'User amy' -and $own -notmatch 'old') 'the block has the new address and user'
    Assert-True ($own -match 'ForwardAgent yes') 'a line the person added stays'
    Assert-True ($own -notmatch 'Port 2222') 'the port of the earlier pairing is gone'
    Assert-Equal ([regex]::Matches($t, '(?m)^Host box\s*$').Count) 1 'still one block for this name'
    Assert-True ($t -match '(?s)Host box-2\s+HostName 192\.0\.2\.11') 'a name that starts the same is another machine: untouched'
    Assert-True ($t -match '(?s)Match host work\s+User me') 'a Match block is not swallowed'
    Assert-True ($t.StartsWith('# mine')) 'the comment at the top stays'
    Add-SshLanHostEntry 'new' '192.0.2.30' 'amy' 'C:\k\id_ed25519_lan'
    Assert-Equal (Get-SshLanPairedHosts)['192.0.2.30'].Alias 'new' 'a new machine gets its own block'
    Assert-Equal (Get-SshLanPairedHosts)['192.0.2.20'].HostKey $pinA 'the pinned key is read back'

    # --- two machines with the same name ---
    Assert-Equal (Get-SshLanFreeAlias 'fresh' '192.0.2.40' $pinB) 'fresh' 'a free name is used as it is'
    Assert-Equal (Get-SshLanFreeAlias 'box' '192.0.2.20' $pinB) 'box' 'the same address keeps its name'
    Assert-Equal (Get-SshLanFreeAlias 'box' '192.0.2.77' $pinA) 'box' 'the same machine at a new address keeps its name'
    Assert-Equal (Get-SshLanFreeAlias 'box' '192.0.2.77' $pinB) 'box-77' 'another machine never takes the name over'

    # --- backups: kept, but not for ever ---
    1..14 | ForEach-Object { [IO.File]::WriteAllText("$cfg.bak-20200101-0000$('{0:00}' -f $_)", 'x') }
    Backup-SshLanFile $cfg
    Assert-Equal @(Get-ChildItem -LiteralPath (Split-Path $cfg) -Filter 'config.bak-*').Count 10 'the newest ten backups are kept'

    # --- authorized_keys that ends without a line break ---
    $keys = Join-Path $box '.ssh\authorized_keys'
    [IO.File]::WriteAllText($keys, 'ssh-ed25519 AAAAfirst one')
    Assert-True (Add-SshLanKeyLine $keys 'ssh-ed25519 AAAAsecond two') 'added'
    Assert-Equal @(Get-Content -LiteralPath $keys).Count 2 'two keys, two lines'
    Assert-True (-not (Add-SshLanKeyLine $keys 'ssh-ed25519 AAAAsecond two')) 'the same key is not added twice'

    # --- the app's own lists after a power cut ---
    $data = Initialize-SshLanDataDirectory
    $list = Join-Path $data 'changes.json'
    foreach ($left in '', "`0`0`0`0", "`r`n") {
        [IO.File]::WriteAllText($list, $left)
        Assert-Equal @(Get-SshLanChanges).Count 0 'an emptied list reads as an empty list'
    }
    $id = Add-SshLanChange @{ machine = 'box'; ip = '192.0.2.20'; mac = ''; os = 'Linux'; action = 'temp-open'; port = 22; rules = @('sshlan-temp-22-202610291530') }
    $newer = Add-SshLanChange @{ machine = 'box'; ip = '192.0.2.20'; mac = ''; os = 'Linux'; action = 'temp-open'; port = 22; rules = @('sshlan-temp-22-202610291930') }
    Complete-SshLanOlderTemp @{ ip = '192.0.2.20'; mac = '' } 22 $newer
    Assert-True ([bool](Get-SshLanText (Get-SshLanChangeById $id) 'undoneAt')) 'opened again: the older opening is not something to undo any more'
    Assert-True (-not (Get-SshLanText (Get-SshLanChangeById $newer) 'undoneAt')) 'the newest one still is'

    # --- the script for the sudo window has to survive Windows, ssh and two shells ---
    $say = "S='sudo -n'`nif [ -z `"`$S`" ]; then exit 77; fi`nprintf '%s' `"it's `$S`""
    $cmd = Get-SshLanSudoCommand $say
    Assert-True ($cmd -notmatch '["$`\\]') 'nothing in it that a Windows command line or a shell would change'
    $back = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([regex]::Match($cmd, 'printf %s (\S+?)\|').Groups[1].Value))
    Assert-Equal $back $say 'and the script comes out as it went in'
    Assert-Equal (Start-SshLanSudoWindow 'box; calc' 'x') $null 'an odd name opens nothing'
} finally {
    $env:USERPROFILE = $was; $env:SSH_LAN_DATA_DIR = $wasData
    Remove-Item -LiteralPath $box -Recurse -Force -ErrorAction SilentlyContinue
}
