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
function Invoke-SshLanHarden { [CmdletBinding()] param($SubnetIn, $Line, $Path) $script:calls.Add("harden $SubnetIn") }

$key = 'ssh-ed25519 AAAA test@box'
function Run([string]$Ip) { $script:calls.Clear(); Invoke-SshLanAddPeer -Line $key -Ip $Ip *>&1 | Out-Null; return ($script:calls -join ' | ') }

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
