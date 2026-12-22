# The real thing: turns SSH on and off on this Windows with the app's own functions, and asks the running server what it does.
# It changes the firewall, sshd_config and the SSH service, so it only runs on a throw-away build machine
param([Parameter(Mandatory)][string]$AppRoot, [switch]$ReportOnly)
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'this changes the PC it runs on: only for a throw-away build machine' }
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'
. (Join-Path $AppRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $AppRoot 'scripts\ssh-lan\ssh-lan.ps1')
$script:Failed = 0
function Check([bool]$Ok, [string]$What) { if (-not $Ok) { $script:Failed++ }; Write-Host "$(if ($Ok) { 'ok    ' } else { 'FAILED' }) $What" }
$sshdExe = @("$env:ProgramFiles\OpenSSH\sshd.exe", "$env:SystemRoot\System32\OpenSSH\sshd.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$conf = "$env:ProgramData\ssh\sshd_config"
# start from what Windows ships, with the server already running (that is when old rules used to stay in force)
if (Test-Path "$env:SystemRoot\System32\OpenSSH\sshd_config_default") { Copy-Item "$env:SystemRoot\System32\OpenSSH\sshd_config_default" $conf -Force }
Set-Service sshd -StartupType Manual; Restart-Service sshd -Force
$ip = Get-SshLanPrimaryLanIp; $cidr = Get-SshLanLocalCidr
$ask = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL')
function Get-Offer { (@(Invoke-SshLanNative $ssh ($ask + @('-o', 'PreferredAuthentications=none', "$env:USERNAME@$ip", 'exit')) 15000 -WithError) -join ' ') -replace '(?s)^.*Permission denied \(([^)]*)\).*$', '$1' }
Write-Host "before: the server offers $(Get-Offer)"
# another tool's rule that lets anybody in (OpenSSH from winget or GitHub leaves one like it), and a server that has never run: no
# settings file, no identity keys
Remove-NetFirewallRule -Name sshd -ErrorAction SilentlyContinue
New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null
Stop-Service sshd -Force; Set-Service sshd -StartupType Disabled
Remove-Item "$env:ProgramData\ssh\ssh_host_*", $conf -Force
$key = Get-SshLanOwnKey
$pub = (Get-Content -LiteralPath "$key.pub" -TotalCount 1).Trim()

Invoke-SshLanHarden -SubnetIn $cidr -Line $pub 6>&1 | ForEach-Object { Write-Host "    $_" }
Check ((Get-Service sshd).Status -eq 'Running') 'the service runs'
$rule = @(Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue)
$from = "$(($rule | Get-NetFirewallAddressFilter).RemoteAddress)"
Check ($rule.Count -eq 1 -and $from -match [regex]::Escape(($cidr -split '/')[0])) "one firewall rule, only for the chosen network ($(($from -replace '\d+\.\d+\.\d+', 'x.x.x')))"
Check (-not @(Get-NetFirewallRule -Name '*OpenSSH-Server*' -ErrorAction SilentlyContinue).Count) "Windows' own allow-anyone rule is gone"
Check (@(Get-NetFirewallRule -Name sshd | Where-Object { "$($_.Enabled)" -eq 'True' }).Count -eq 0) 'and so is the one another tool had made'
Check (@(Get-ChildItem "$env:ProgramData\ssh\ssh_host_*_key").Count -gt 0) 'a server that had never run made its keys first'
# what the config means for someone who is not an administrator, and for one who is
foreach ($who in "user=somebody,host=pc,addr=$ip", "user=$env:USERNAME,host=pc,addr=$ip") {
    $eff = @(Invoke-SshLanNative $sshdExe @('-T', '-C', $who) 15000)
    $name = ($who -split '[=,]')[1]
    foreach ($want in 'passwordauthentication no', 'kbdinteractiveauthentication no', 'authenticationmethods publickey', 'maxauthtries 3', "allowusers $env:USERNAME") {
        Check ([bool]@($eff | Where-Object { $_.Trim() -eq $want }).Count) "sshd reads '$($want -replace [regex]::Escape($env:USERNAME), 'me')' for $(if ($name -eq 'somebody') { 'another user' } else { 'an administrator' })"
    }
}
$offer = Get-Offer
Check ($offer -eq 'publickey') "the running server takes keys only (offers: $offer)"
[void](Invoke-SshLanNative $ssh ($ask + @('-o', 'IdentitiesOnly=yes', '-i', $key, "$env:USERNAME@$ip", 'hostname')) 20000)
Check ($global:SshLanNativeExit -eq 0) 'this PC logs in with its own key'

# pressed a second time: nothing doubled, nothing lost
Invoke-SshLanHarden -SubnetIn $cidr -Line $pub *> $null
Check (@(Get-NetFirewallRule -Name sshd-lan).Count -eq 1) 'pressed again: still one rule'
Check (@(Get-Content -LiteralPath $conf | Where-Object { $_ -match '^\s*AllowUsers\s' }).Count -eq 1) 'pressed again: still one AllowUsers line'

# accounts Windows allows and SSH settings trip over: a space, capitals, Thai letters. Administrators, as the first account of a PC is
foreach ($who in 'Somchai Jaidee', ('\u0e2a\u0e21\u0e0a\u0e32\u0e22 \u0e43\u0e08\u0e14\u0e35' | ForEach-Object { [regex]::Unescape($_) })) {
    $b = [byte[]]::new(18); [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    New-LocalUser -Name $who -Password (ConvertTo-SecureString ('Aa1!' + [BitConverter]::ToString($b)) -AsPlainText -Force) | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $who
    $LoginUser = $who; Invoke-SshLanHarden -SubnetIn $cidr -Line $pub *> $null
    $said = "$(@(Invoke-SshLanNative $ssh ($ask + @('-o', 'IdentitiesOnly=yes', '-i', $key, "$who@$ip", 'hostname')) 40000 -WithError) -join ' ')"
    Check ($global:SshLanNativeExit -eq 0) "an account named '$who' logs in with a key ($said)"
    Remove-LocalUser -Name $who
}
$LoginUser = $env:USERNAME; Invoke-SshLanHarden -SubnetIn $cidr -Line $pub *> $null

# the invite link and its rule
$inv = Start-SshLanInviteServer
$web = $null; try { $web = Invoke-WebRequest "$($inv.Url)join.cmd" -UseBasicParsing -TimeoutSec 10 } catch { }
Check ($web -and $web.StatusCode -eq 200) 'the invite link answers'
Check (@(Get-NetFirewallRule -Name sshlan-invite -ErrorAction SilentlyContinue).Count -eq 1) 'and has its firewall rule'
& $inv.Stop
Check (-not @(Get-NetFirewallRule -Name sshlan-invite -ErrorAction SilentlyContinue).Count) 'stopped: the rule is gone'

Invoke-SshLanRemove 6>&1 | ForEach-Object { Write-Host "    $_" }
Check ((Get-Service sshd).Status -eq 'Stopped') 'turned off: the service is stopped'
Check (-not @(Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue).Count) 'turned off: the rule is gone'
Check (-not (Test-SshLanPort $ip 22 1000)) 'turned off: port 22 no longer answers'
Write-Host "$($script:Failed) failed"
exit $(if ($script:Failed -and -not $ReportOnly) { 1 } else { 0 })
