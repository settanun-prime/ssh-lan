. "$PSScriptRoot\assert.ps1"
Add-Type -AssemblyName System.Drawing

# the app icon is a designed file (small-size cut up to 47 px), not a shrunk PNG
$ico = [IO.File]::ReadAllBytes((Join-Path $TestRoot 'assets\ssh-lan.ico'))
Assert-Equal ([BitConverter]::ToUInt16($ico, 0)) 0 'ico reserved'
Assert-Equal ([BitConverter]::ToUInt16($ico, 2)) 1 'ico type = icon'
$n = [BitConverter]::ToUInt16($ico, 4)
$sizes = @()
for ($i = 0; $i -lt $n; $i++) {
    $e = 6 + 16 * $i
    $w = $ico[$e]; if ($w -eq 0) { $w = 256 }
    $len = [BitConverter]::ToUInt32($ico, $e + 8); $off = [BitConverter]::ToUInt32($ico, $e + 12)
    $sizes += $w
    Assert-True ($off + $len -le $ico.Length) "entry $w stays inside the file"
    Assert-True ($ico[$off] -eq 0x89 -and $ico[$off + 1] -eq 0x50 -and $ico[$off + 2] -eq 0x4E -and $ico[$off + 3] -eq 0x47) "entry $w is a PNG"
    $ms = New-Object IO.MemoryStream(, $ico[$off..($off + $len - 1)])
    $img = [Drawing.Image]::FromStream($ms)
    Assert-True ($img.Width -eq $w -and $img.Height -eq $w) "entry $w really is $w x $w (it is $($img.Width) x $($img.Height))"
    $img.Dispose(); $ms.Dispose()
}
Assert-Equal ($sizes -join ',') '16,24,32,48,64,128,256' 'every size Windows asks for is there, 256 included'

# the header logo is a square, at least 256 px
$logo = [Drawing.Image]::FromFile((Join-Path $TestRoot 'assets\ssh-lan-logo.png'))
try { Assert-True ($logo.Width -eq $logo.Height -and $logo.Width -ge 256) "logo is a 256+ px square (it is $($logo.Width) x $($logo.Height))" } finally { $logo.Dispose() }

# a normal build must not overwrite the designed icon with a shrunk copy of the PNG
$bl = [IO.File]::ReadAllText((Join-Path $TestRoot 'scripts\build-launcher.ps1'))
Assert-True ($bl -match '\$makeIcon = \$RegenerateIcon -or -not \(Test-Path -LiteralPath \$iconPath\)') 'the build keeps an existing icon unless -RegenerateIcon is given'
Assert-True ($bl -match '(?m)^param\(\[switch\]\$RegenerateIcon\)') 'the switch exists'
