param($AppRoot)
$ErrorActionPreference = 'Stop'; $env:SSH_LAN_UI = '1'; $env:SSH_LAN_DATA_DIR = Join-Path $env:RUNNER_TEMP 'probe-data'
. (Join-Path $AppRoot 'scripts\ssh-lan-common.ps1'); . (Join-Path $AppRoot 'scripts\ssh-lan\ssh-lan.ps1')
$ssh = Get-SshLanSshExe; $one = '10.77.0.11'
$ask = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', (Join-Path $env:RUNNER_TEMP 'sshlan-test-key'), "peer@$one")
function OnPc([string]$Ps, [int]$Ms = 60000) { $w = [Diagnostics.Stopwatch]::StartNew(); $o = (@(Invoke-SshLanNative $ssh ($ask + @('powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + (ConvertTo-SshLanEncodedCommand ('$ProgressPreference="SilentlyContinue"; ' + $Ps)))) $Ms -WithError) -join "`n").Trim(); "   [$([int]$w.Elapsed.TotalMilliseconds) ms, exit $global:SshLanNativeExit] $o" }
function Say($t) { Write-Host "=== $t" }
$me = Get-SshLanPrimaryLanIp; $u = Get-SshLanLoginName; $leaf = $script:SshLanCfg.identityFile
$key = Get-SshLanOwnKey; Invoke-SshLanHarden -SubnetIn (Get-SshLanLocalCidr)
$pub = Get-SshLanOwnKeyLine
OnPc "Add-Content C:\ProgramData\ssh\administrators_authorized_keys '$pub'; ssh -V 2>&1 | % { `"`$_`" }"
Add-SshLanHostEntry 'pc-one' $one 'peer' $key '' (Get-SshLanRemoteHostKey $one) 'PC-ONE'
$theirs = Get-SshLanPeerKey 'pc-one' 'Windows'; Say "peer key $($theirs.Length)"
"let in: $(Add-SshLanPeerHere $theirs $one)"
Say 'the command the old version told people to type'
OnPc "ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new $u@$me hostname; `"rc `$LASTEXITCODE`""
Say 'the same with the right key'
OnPc "ssh -o BatchMode=yes -o ConnectTimeout=8 -i `$env:USERPROFILE\.ssh\$leaf $u@$me hostname; `"rc `$LASTEXITCODE`""
OnPc "ssh -n -o BatchMode=yes -o ConnectTimeout=8 -i `$env:USERPROFILE\.ssh\$leaf $u@$me hostname; `"rc `$LASTEXITCODE`""
Say 'one ssh inside another: ways to read it'
$arg = "'-n','-o','BatchMode=yes','-o','ConnectTimeout=8','-i',`"`$env:USERPROFILE\.ssh\$leaf`",'$u@$me','hostname'"
OnPc "`$p=Start-Process ssh -ArgumentList $arg -NoNewWindow -PassThru -RedirectStandardOutput C:\o1 -RedirectStandardError C:\o2; `$null=`$p.Handle; `"done `$(`$p.WaitForExit(15000)) rc `$(`$p.ExitCode)`"; gc C:\o1,C:\o2" 30000
$bad = $arg -replace "'-i',.*?,'", "'-o','IdentityFile=none','"
OnPc "`$p=Start-Process ssh -ArgumentList $bad -NoNewWindow -PassThru -RedirectStandardOutput C:\o1 -RedirectStandardError C:\o2; `$null=`$p.Handle; `"done `$(`$p.WaitForExit(15000)) rc `$(`$p.ExitCode)`"; gc C:\o1,C:\o2" 30000
OnPc "ssh -n -o BatchMode=yes -i `$env:USERPROFILE\.ssh\$leaf $u@$me hostname 2>`$null; `"rc `$LASTEXITCODE`"" 20000
OnPc "`$x = ssh -n -o BatchMode=yes -i `$env:USERPROFILE\.ssh\$leaf $u@$me hostname; `"rc `$LASTEXITCODE got `$x`"" 20000
Say 'new: way back'
Enable-SshLanBack 'pc-one' $one 'Windows'
OnPc 'Get-Content $env:USERPROFILE\.ssh\config'
$h = $env:COMPUTERNAME.ToLower()
OnPc "ssh -o BatchMode=yes -o ConnectTimeout=8 $h hostname; `"rc `$LASTEXITCODE`""
function T($What, [scriptblock]$Do) { $w = [Diagnostics.Stopwatch]::StartNew(); $r = & $Do; Write-Host "--- ${What}: $([int]$w.Elapsed.TotalMilliseconds) ms: $($r | ConvertTo-Json -Compress)" }
T 'check back' { Test-SshLanBack 'pc-one' 'Windows' }
Say 'firewall on, address gone'
Set-NetFirewallProfile -All -Enabled True; Set-NetFirewallRule -Name sshd-lan -RemoteAddress (Get-SshLanLocalCidr)
T 'check back' { Test-SshLanBack 'pc-one' 'Windows' }
Repair-SshLanLink -Alias 'pc-one' -Ip $one -User 'peer' -Os 'Windows' -HostKey (Get-SshLanRemoteHostKey $one) -Name 'PC-ONE' -Ask { param($Text) Write-Host "asked: $Text"; $true }
"rule: $((Get-NetFirewallRule -Name sshd-lan | Get-NetFirewallAddressFilter).RemoteAddress)"
Say 'open again keeps it'; Invoke-SshLanHarden -SubnetIn (Get-SshLanLocalCidr); "rule: $((Get-NetFirewallRule -Name sshd-lan | Get-NetFirewallAddressFilter).RemoteAddress)"
T 'check back' { Test-SshLanBack 'pc-one' 'Windows' }
Say 'their key taken out here'; $kf=(Get-SshLanAdminKeyFile).Path; $keep=[IO.File]::ReadAllBytes($kf); $blob=$theirs.Split(' ')[1]; [IO.File]::WriteAllLines($kf,[string[]]@([IO.File]::ReadAllLines($kf)|?{-not $_.Contains($blob)}))
T 'check back' { Test-SshLanBack 'pc-one' 'Windows' }
[IO.File]::WriteAllBytes($kf,$keep)
Say 'service off'; Stop-Service sshd -Force
T 'check back' { Test-SshLanBack 'pc-one' 'Windows' }
Repair-SshLanLink -Alias 'pc-one' -Ip $one -User 'peer' -Os 'Windows' -Ask { param($Text) Write-Host "asked: $Text"; $true }
Start-Service sshd
Say 'a dead address from here'
T 'login' { Test-SshLanLogin 'peer@10.77.0.99' }
Say 'everything'; Test-SshLanEverything
Say 'another identity'; [IO.File]::WriteAllText((Join-Path $env:USERPROFILE '.ssh\known_hosts'), "$one ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA`n")
"go on: $(Confirm-SshLanHostKey $one "peer@$one" -Ask { param($Text) Write-Host "asked: $Text"; $false })"
"password offered: $(Test-SshLanPasswordOffered "peer@$one"), here: $(Test-SshLanPasswordOffered "$u@$me")"
T 'facts' { Get-SshLanInboundFacts $one }
exit 0
