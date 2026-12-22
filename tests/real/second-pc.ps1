# Other Windows machines for buttons.ps1, on a network of their own beside the build machine: Windows Server Core containers, each
# with its own name, address, disk, users and OpenSSH server. Everything the app does to them goes over the network, as at home.
# The test looks inside them over SSH with a key of its own (peer has a password, and docker starts nothing as a user with one).
# A container has no Windows Firewall service, so in there (only there) the firewall commands write down what they were asked for
param([string]$Work = (Join-Path $env:RUNNER_TEMP "sshlan-pcs"))
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'only for a throw-away build machine' }
$ErrorActionPreference = 'Continue'
$sw = [Diagnostics.Stopwatch]::StartNew()
$image = 'mcr.microsoft.com/windows/servercore:ltsc2025'
# the engine is not always up yet when the job starts
for ($t = 0; $t -lt 24; $t++) { docker version *> $null; if (-not $LASTEXITCODE) { break }; Start-Service docker -ErrorAction SilentlyContinue; Start-Sleep -Seconds 5 }
docker pull -q $image; if ($LASTEXITCODE) { throw 'the image could not be fetched' }
Write-Host "image here after $([int]$sw.Elapsed.TotalSeconds) s"
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $b = [byte[]]::new(12); $rng.GetBytes($b)
$pw = 'Aa1!' + ([BitConverter]::ToString($b) -replace '-', '')
Set-Content -LiteralPath (Join-Path $Work 'setup.ps1') -Encoding UTF8 -Value @'
param([string]$Pw, [string]$Key)
$ErrorActionPreference = 'Stop'
net user peer $Pw /add /y | Out-Null
$adm = ([Security.Principal.SecurityIdentifier]'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
net localgroup $adm peer /add | Out-Null
$m = 'C:\Program Files\WindowsPowerShell\Modules\NetSecurity'; New-Item -ItemType Directory -Force $m | Out-Null
Set-Content "$m\NetSecurity.psm1" -Encoding UTF8 -Value @"
function Note([string]`$t) { Add-Content C:\pc\firewall.log `$t }
function Get-NetFirewallRule { param([string[]]`$Name, [string]`$DisplayName, [string[]]`$Group, `$ErrorAction) }
function New-NetFirewallRule { param(`$Name, `$DisplayName, `$Protocol, `$LocalPort, `$Action, [string[]]`$RemoteAddress, `$Profile, `$Direction, `$Description) Note "new `$Name `$Protocol `$LocalPort `$Action `$(`$RemoteAddress -join ',')"; [pscustomobject]@{ Name = `$Name } }
function Remove-NetFirewallRule { param([Parameter(ValueFromPipeline)]`$In, `$Name) process { Note "remove `$Name `$(`$In.Name)" } }
function Set-NetFirewallRule { param([Parameter(ValueFromPipeline)]`$In, `$Name, [string[]]`$RemoteAddress) process { Note "set `$Name `$(`$RemoteAddress -join ',')" } }
function Get-NetFirewallAddressFilter { param([Parameter(ValueFromPipeline)]`$In) process { } }
function Get-NetFirewallPortFilter { param([Parameter(ValueFromPipeline)]`$In) process { } }
function Get-NetFirewallProfile { }
"@
Set-Content C:\pc\web.ps1 -Encoding UTF8 -Value @"
`$l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, 80); `$l.Start()
while (`$true) { `$c = `$l.AcceptTcpClient(); try { `$s = `$c.GetStream(); `$s.ReadTimeout = 2000; `$b = [byte[]]::new(4096); `$n = `$s.Read(`$b, 0, 4096)
  Add-Content C:\pc\web.log ([Text.Encoding]::ASCII.GetString(`$b, 0, `$n) -replace '\s+', ' ')
  `$r = [Text.Encoding]::ASCII.GetBytes("HTTP/1.0 200 OK``r``nServer: test-pc``r``nContent-Type: text/html``r``n``r``n<title>`$env:COMPUTERNAME</title>hello"); `$s.Write(`$r, 0, `$r.Length) } catch { } finally { `$c.Close() } }
"@
Set-Service sshd -StartupType Automatic; Start-Service sshd
$k = "$env:ProgramData\ssh\administrators_authorized_keys"; Set-Content $k $Key -Encoding ascii; icacls $k /setowner '*S-1-5-32-544' | Out-Null; icacls $k /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
"$env:COMPUTERNAME sshd $((Get-Service sshd).Status) schedule $((Get-Service schedule -EA SilentlyContinue).Status)"
'@
$keyFile = Join-Path $env:RUNNER_TEMP 'sshlan-test-key'
cmd /c "ssh-keygen -q -t ed25519 -N `"`" -C test-only -f `"$keyFile`""
icacls $keyFile /inheritance:r /grant "${env:USERNAME}:F" | Out-Null
$pub = (Get-Content "$keyFile.pub" -TotalCount 1).Trim()
docker network create -d nat --subnet 10.77.0.0/24 --gateway 10.77.0.1 pcs | Out-Null
$i = 10
foreach ($n in 'PC-ONE', 'PC-TWO', 'PC-THREE') {
    $i++
    docker run -d --name $n --hostname $n --network pcs --ip "10.77.0.$i" -v "${Work}:C:\pc-share" $image ping -t localhost | Out-Null
    docker exec $n powershell -NoProfile -ExecutionPolicy Bypass -Command "New-Item -ItemType Directory -Force C:\pc | Out-Null; & C:\pc-share\setup.ps1 -Pw '$pw' -Key '$pub'"
    docker exec -d $n powershell -NoProfile -ExecutionPolicy Bypass -File C:\pc\web.ps1
}
Write-Host "three machines up after $([int]$sw.Elapsed.TotalSeconds) s"
Remove-Item (Join-Path $Work 'setup.ps1')
Write-Host "::add-mask::$pw"
"SSHLAN_TEST_PW=$pw" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
"SSHLAN_TEST_SHARE=$Work" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
foreach ($k in 11..13) { $c = [Net.Sockets.TcpClient]::new(); try { "10.77.0.$k port 22: $($c.ConnectAsync("10.77.0.$k", 22).Wait(3000))" } catch { "10.77.0.$k port 22: $($_.Exception.InnerException.Message)" } finally { $c.Close() } }
exit 0
