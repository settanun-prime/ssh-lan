. "$PSScriptRoot\assert.ps1"
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\topology.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\map-svg.ps1')

# a router, a server with findings, a name carrying markup, and a peer outside the LAN: every card the exporter draws
function New-TestNode([hashtable]$H) {
    $n = [ordered]@{
        Key = ''; Ip = ''; Mac = ''; Name = ''; Label = ''; Kind = 'unknown'; Os = ''; Online = $true; Color = 'gray'
        IsSelf = $false; IsRouter = $false; Alias = ''; Ports = @(); Findings = @(); Red = 0; Amber = 0; Paired = $false; LinkSpeed = 0
    }
    foreach ($k in $H.Keys) { $n[$k] = $H[$k] }
    return [pscustomobject]$n
}
$gw = New-TestNode @{ Key = 'M1'; Ip = '10.9.8.20'; Mac = '02-00-00-00-00-0B'; Name = 'BOX-A'; Label = 'BOX-A'; Kind = 'router'; Os = 'Windows'; IsRouter = $true; Color = 'green'; LinkSpeed = 1000 }
$sv = New-TestNode @{ Key = 'M2'; Ip = '10.9.8.21'; Mac = '02-00-00-00-00-0C'; Name = 'BOX-B'; Label = 'BOX-B'; Kind = 'server'; Os = 'Linux'; Color = 'red'; Red = 2; Amber = 1; Paired = $true; Alias = 'box-b' }
$mk = New-TestNode @{ Key = 'M3'; Ip = '10.9.8.22'; Mac = '02-00-00-00-00-0D'; Name = 'A<B>&C'; Label = 'A<B>&C'; Kind = 'printer'; Os = 'Linux'; Color = 'amber'; Amber = 1 }
# an offline box draws the faded cable path, which is where a quoting mistake hides
$off = New-TestNode @{ Key = 'M4'; Ip = '10.9.8.23'; Mac = '02-00-00-00-00-0E'; Name = 'BOX-C'; Label = 'BOX-C'; Kind = 'laptop'; Os = 'Windows'; Online = $false }
$peer = New-TestNode @{ Key = 'ts:phone'; Ip = '100.93.108.68'; Name = 'phone'; Label = 'phone'; Kind = 'phone'; Os = 'android' }
$model = [pscustomobject]@{ Nodes = @($gw, $sv, $mk, $off); Tailscale = @($peer); Router = $gw; AuditTime = '2026-12-01 10:00'; HasTailscale = $true }
$layout = Get-SshLanTopologyLayout $model 'link' 'subnet' 1100
$stamp = [datetime]'2026-12-01T10:00:00'
$svg = ConvertTo-SshLanMapSvg $model $layout -Version '0.0.0' -Now $stamp

Assert-True ($svg.StartsWith('<?xml')) 'a standalone document, not a fragment'
Assert-True ($svg -match '<svg ') 'has an svg root'
Assert-True ($svg.TrimEnd().EndsWith('</svg>')) 'the document is closed'
$parsed = $null
try { $parsed = [xml]$svg } catch { }
Assert-True ([bool]$parsed) 'the file parses as xml (nothing unescaped got in)'
Assert-True ($svg -match 'BOX-A' -and $svg -match 'BOX-B') 'machine names stay readable'
Assert-True ($svg -match 'A&lt;B&gt;&amp;C') 'a name carrying markup is escaped, not injected'
Assert-True ($svg -match 'กล่อง|แผนผังเครือข่าย') 'the title is there so the file explains itself'

# default: nothing real leaves this PC
Assert-True (-not ($svg -match '10\.9\.8\.')) 'no real LAN address by default'
Assert-True (-not ($svg -match '02-00-00-00-00-0')) 'no real MAC by default'
Assert-True (-not ($svg -match '100\.93\.')) 'no real tailnet address by default'
Assert-True ($svg -match '192\.0\.2\.\d+') 'LAN addresses become documentation-range placeholders'
Assert-True ($svg -match '100\.64\.0\.\d+') 'a tailnet address keeps a tailnet-looking placeholder'
Assert-True ($svg -match 'ถูกแทนที่') 'the file says the addresses were replaced'

# the switch is honest the other way too
$plain = ConvertTo-SshLanMapSvg $model $layout -Unredacted -Version '0.0.0' -Now $stamp
Assert-True ($plain -match '10\.9\.8\.21') 'unredacted keeps the real address'
Assert-True ($plain -match '02-00-00-00-00-0C') 'unredacted keeps the real MAC'
Assert-True (-not ($plain -match 'ถูกแทนที่ด้วย')) 'unredacted says so instead'

# same input, same file: a diff between two saves shows only what really changed
Assert-Equal (ConvertTo-SshLanMapSvg $model $layout -Version '0.0.0' -Now $stamp) $svg 'the same data gives the same file'

# one cable per device plus the internet line, one card per node
Assert-True ([regex]::Matches($svg, '<rect ').Count -ge 4) 'cards and boxes are drawn'
Assert-True ([regex]::Matches($svg, '<polyline ').Count -ge 3) 'the cables are drawn'
Assert-True (-not ($svg -match 'NaN')) 'no broken numbers in the geometry'
Assert-True (-not ($svg -match '`')) 'no PowerShell escape leaks into the file'
Assert-True (-not ($svg -match 'stroke-opacity=\"0.45\"[^/>]*`')) 'the faded cable attribute is plain xml'
