# the app edits two files people depend on: ~/.ssh/config and sshd_config. It may only touch its own lines.
. "$PSScriptRoot\assert.ps1"
$realProfile = $env:USERPROFILE; $realData = $env:ProgramData
$tmp = Join-Path $env:TEMP ('sshlan-cfgsafe-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path (Join-Path $tmp '.ssh'), (Join-Path $tmp 'ssh') | Out-Null
$env:SSH_LAN_DATA_DIR = Join-Path $tmp 'data'
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')
try {
    $env:USERPROFILE = $tmp; $env:ProgramData = $tmp

    # --- client: "set this PC up to connect" re-points its own name only ---
    function Find-SshLanServerIp { '192.0.2.77' }
    $script:SshLanCfg = [pscustomobject]@{ hostAlias = 'ssh-lan'; identityFile = 'id_ed25519_lan'; serverUser = 'alice' }
    $cfg = Join-Path $tmp '.ssh\config'
    $before = "Host work`r`n  HostName 198.51.100.10`r`n  User bob`r`n`r`nHost ssh-lan-nas`r`n  HostName 192.0.2.5`r`n`r`nHost ssh-lan 192.0.2.40`r`n  HostName 192.0.2.40`r`n  User alice`r`n`r`nHost git`r`n  HostName 203.0.113.9`r`n"
    [IO.File]::WriteAllText($cfg, $before)
    [void](Set-ClientSshConfig)
    $after = [IO.File]::ReadAllText($cfg)
    Assert-True ($after -match '(?m)^Host work\r?\n  HostName 198\.51\.100\.10\r?$') "the first host in the file keeps its address:`n$after"
    Assert-True ($after -match '(?m)^Host git\r?\n  HostName 203\.0\.113\.9\r?$') 'a host after ours keeps its address'
    Assert-True ($after -match '(?m)^Host ssh-lan-nas\r?\n  HostName 192\.0\.2\.5\r?$') 'a name that only starts like ours is another machine'
    Assert-True ($after -match '(?m)^Host ssh-lan 192\.0\.2\.77\r?\n  HostName 192\.0\.2\.77\r?$') 'our own entry follows the server'
    Assert-Equal ([regex]::Matches($after, '192\.0\.2\.77').Count) 2 'and nothing else in the file does'

    # --- server: a setting written after a Match line only counts for that Match (Windows ships one for administrators) ---
    $sshd = Join-Path $tmp 'ssh\sshd_config'
    $stock = @('#Port 22', '#MaxAuthTries 6', '#PubkeyAuthentication yes', '#PasswordAuthentication yes', '#PermitEmptyPasswords no', 'Subsystem	sftp	sftp-server.exe',
        '', 'Match Group administrators', '       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys')
    [IO.File]::WriteAllLines($sshd, $stock)
    $want = @{ PasswordAuthentication = 'no'; PubkeyAuthentication = 'yes'; KbdInteractiveAuthentication = 'no'; AuthenticationMethods = 'publickey'; PermitEmptyPasswords = 'no'; MaxAuthTries = '3'; AllowUsers = 'alice' }
    Set-SshLanSshdConfig -Settings $want
    $lines = @(Get-Content -LiteralPath $sshd)
    $match = @(0..($lines.Count - 1) | Where-Object { $lines[$_] -match '^\s*Match\s' })[0]
    foreach ($k in $want.Keys) {
        $at = @(0..($lines.Count - 1) | Where-Object { $lines[$_] -match "^\s*$k\s" })
        Assert-Equal $at.Count 1 "$k is written once"
        Assert-True ($at[0] -lt $match) "$k is above the first Match line, so it holds for everyone (line $($at[0]), Match at $match)"
        Assert-Equal $lines[$at[0]] "$k $($want[$k])" "$k value"
    }
    Assert-True (($lines -join "`n") -match 'Match Group administrators\n\s+AuthorizedKeysFile __PROGRAMDATA__') 'the administrators block is still whole'

    # a PC set up by an earlier version has our lines inside the administrators block: pressing the button again repairs it
    [IO.File]::WriteAllLines($sshd, @($stock + @('AllowUsers olduser', 'KbdInteractiveAuthentication no', 'AuthenticationMethods publickey')))
    Set-SshLanSshdConfig -Settings $want
    $lines = @(Get-Content -LiteralPath $sshd)
    $match = @(0..($lines.Count - 1) | Where-Object { $lines[$_] -match '^\s*Match\s' })[0]
    foreach ($k in 'AllowUsers', 'KbdInteractiveAuthentication', 'AuthenticationMethods') {
        $at = @(0..($lines.Count - 1) | Where-Object { $lines[$_] -match "^\s*$k\s" })
        Assert-True ($at.Count -eq 1 -and $at[0] -lt $match) "$k moved out of the administrators block (at $($at -join ','), Match at $match)"
    }
    Assert-True (-not (($lines -join "`n") -match 'olduser')) 'the stale user does not override the new one for administrators'

    # a Match block the person wrote is theirs
    [IO.File]::WriteAllLines($sshd, @($stock[0..6] + @('Match User backup', '    PasswordAuthentication yes', '    MaxAuthTries 9')))
    Set-SshLanSshdConfig -Settings $want
    $text = [IO.File]::ReadAllText($sshd)
    Assert-True ($text -match 'Match User backup\r?\n    PasswordAuthentication yes\r?\n    MaxAuthTries 9') "someone's own Match block is not rewritten:`n$text"

    # --- a scan returns machines and nothing else, also when it writes a machine's identity into ~/.ssh/config ---
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start(); $port = $l.LocalEndpoint.Port
    try {
        [IO.File]::WriteAllText($cfg, "Host box`r`n  HostName 127.0.0.1`r`n  Port $port`r`n  User u`r`n")
        $rows = @(Find-SshLanLanDevices '127.0.0.1')
        Assert-True ($rows.Count -ge 1) 'the scan answers'
        Assert-Equal (@($rows | Where-Object { $_ -is [bool] -or -not $_.Ip }).Count) 0 "only machines come back (got: $(($rows | ForEach-Object { $_.GetType().Name }) -join ', '))"
    } finally { $l.Stop() }
} finally {
    $env:USERPROFILE = $realProfile; $env:ProgramData = $realData
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
