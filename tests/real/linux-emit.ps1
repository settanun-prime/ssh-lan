# writes the scripts the app sends to a Linux machine into files, exactly as it makes them, for linux.sh to run for real
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Lan)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
foreach ($f in 'audit-collect', 'control', 'invite', 'link') { . (Join-Path $root "scripts/ssh-lan/$f.ps1") }
function Put([string]$Name, [string]$Text) { [IO.File]::WriteAllText((Join-Path $Out $Name), ($Text -replace "`r", ''), (New-Object Text.UTF8Encoding $false)) }
$now = Get-SshLanTempMinute (Get-Date)
Put 'facts.sh' (Get-SshLanLinuxFactsScript)
Put 'harden.txt' (Get-SshLanHardenCommand 'Linux')
Put 'fw-on.sh' (Get-SshLanControlScript 'Linux' 'firewall-on' @{ Lan = $Lan; Keep = @(8080) })
Put 'close.sh' (Get-SshLanControlScript 'Linux' 'close' @{ Port = 8080 })
Put 'reopen.sh' (Get-SshLanControlScript 'Linux' 'reopen' @{ Port = 8080 })
Put 'temp-long.sh' (Get-SshLanTempOpenScript 'Linux' 9090 $now.AddHours(4) $false)
Put 'temp-short.sh' (Get-SshLanTempOpenScript 'Linux' 9090 $now.AddMinutes(3) $false)
Put 'temp-close.sh' (Get-SshLanTempCleanupScript 'Linux' @((Get-SshLanTempRuleName 9091 $now.AddHours(1))) @{})
Put 'temp-other.sh' (Get-SshLanTempOpenScript 'Linux' 9091 $now.AddHours(1) $false)
# the way back: this machine gets a name on the other one, which then logs in here
. (Join-Path $root 'scripts/ssh-lan-common.ps1')
Put 'back.txt' (Get-SshLanBackCommand -Os 'Linux' -Set -Name 'app-pc' -User $env:USER -Ip '192.0.2.5' -KeyName 'id_ed25519_lan')
Put 'back-check.txt' (Get-SshLanBackCommand -Os 'Linux' -Name 'app-pc' -User $env:USER -Ip '192.0.2.5' -KeyName 'id_ed25519_lan')
# the way with a password window: the whole command line goes through ssh as one argument
Put 'sudo-close.txt' (Get-SshLanSudoCommand (Get-SshLanControlScript 'Linux' 'close' @{ Port = 8080 }))
