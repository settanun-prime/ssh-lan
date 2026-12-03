. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')

# Invoke-SshLanAddPeer against stand-ins: nothing here touches this PC's firewall or sshd
$script:calls = New-Object System.Collections.Generic.List[string]
$script:rule = $null
function Assert-SshLanAdmin { }
function Get-Service { [CmdletBinding()] param($Name) [pscustomobject]@{ Name = 'sshd'; Status = 'Running' } }
function Get-NetFirewallRule { [CmdletBinding()] param($Name) $script:rule }
function Get-NetFirewallAddressFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { [pscustomobject]@{ RemoteAddress = @($InputObject.Addr) } } }
function Set-NetFirewallRule { [CmdletBinding()] param($Name, $RemoteAddress) $script:calls.Add("set $Name " + (@($RemoteAddress) -join ',')) }
function Invoke-SshLanAddClient { [CmdletBinding()] param($Line, $Path) $script:calls.Add('addclient') }
function Invoke-SshLanHarden { [CmdletBinding()] param($SubnetIn, $Line, $Path) $script:calls.Add("harden $SubnetIn"); if ($script:HardenMakesRule) { $script:rule = [pscustomobject]@{ Addr = $SubnetIn } } }

$key = 'ssh-ed25519 AAAA test@box'
function Run([string]$Ip) { $script:calls.Clear(); Invoke-SshLanAddPeer -Line $key -Ip $Ip *>&1 | Out-Null; return ($script:calls -join ' | ') }
function Run2([string]$Ip, [string[]]$Extra) { $script:calls.Clear(); Invoke-SshLanAddPeer -Line $key -Ip $Ip -ExtraIp $Extra *>&1 | Out-Null; return ($script:calls -join ' | ') }

# SSH was never opened here: full setup, closed to that one address
$script:rule = $null
Assert-Equal (Run '10.9.8.7') 'harden 10.9.8.7/32' 'first time: set up SSH for that one address only'

# already open to the whole LAN: key only, the firewall stays as the person set it
$script:rule = [pscustomobject]@{ Addr = '10.9.8.0/255.255.255.0' }
Assert-Equal (Run '10.9.8.7') 'addclient' 'covered by the LAN range (dotted mask as Windows reports it): no firewall change'

# open to one other machine: add the new one beside it, nothing wider
$script:rule = [pscustomobject]@{ Addr = '10.9.8.9' }
Assert-Equal (Run '10.9.8.7') 'addclient | set sshd-lan 10.9.8.9,10.9.8.7/32' 'narrow rule: the new address is added next to the old one'

# a key sent without an address: key only
$script:rule = [pscustomobject]@{ Addr = '10.9.8.9' }
Assert-Equal (Run '') 'addclient' 'no IP: the firewall is left alone'
$script:rule = $null
Assert-Equal (Run '') 'addclient' 'no IP and no rule: key only (as before)'

# a peer that sent two addresses (LAN and Tailscale): each let in on its own, nothing wider
$script:rule = $null
Assert-Equal (Run2 '10.9.8.7' @('100.64.0.7')) 'harden 10.9.8.7/32' 'first time: SSH is set up for the LAN address (the extra one waits for the rule to exist)'
$script:rule = [pscustomobject]@{ Addr = '10.9.8.9' }
Assert-Equal (Run2 '10.9.8.7' @('100.64.0.7')) 'addclient | set sshd-lan 10.9.8.9,10.9.8.7/32 | set sshd-lan 10.9.8.9,100.64.0.7/32' 'an existing rule gets both, one after the other (mock rule does not change between calls)'
$script:rule = [pscustomobject]@{ Addr = '10.9.8.0/24' }
Assert-Equal (Run2 '10.9.8.7' @('100.64.0.7')) 'addclient | set sshd-lan 10.9.8.0/24,100.64.0.7/32' 'the LAN address is already covered by the range; only the tailnet one is added'
Assert-Equal (Run2 '10.9.8.7' @('')) 'addclient' 'an empty extra address is ignored'

# the real first-time flow: Harden creates the rule, then the Tailscale address is let in on top of it
$script:HardenMakesRule = $true; $script:rule = $null
Assert-Equal (Run2 '10.9.8.7' @('100.64.0.7')) 'harden 10.9.8.7/32 | set sshd-lan 10.9.8.7/32,100.64.0.7/32' 'first time with two addresses: SSH set up for the LAN address, then the tailnet one added next to it'
# a peer that sent ONLY a Tailscale address: its key is added and nothing else is switched on (the old "no address" behaviour)
$script:rule = $null
Assert-Equal (Run2 '' @('100.64.0.7')) 'addclient' 'tailnet address only and no rule: key only, SSH is not turned on'
# with a rule, the tailnet-only peer is let in (the person already opened SSH)
$script:rule = [pscustomobject]@{ Addr = '10.9.8.0/24' }
Assert-Equal (Run2 '' @('100.64.0.7')) 'addclient | set sshd-lan 10.9.8.0/24,100.64.0.7/32' 'tailnet address only with an existing rule: added next to the range'
$script:HardenMakesRule = $false
