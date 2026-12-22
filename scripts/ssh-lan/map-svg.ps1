# --- map-svg: the live map as one standalone SVG file, in the homelab-diagram idiom ---
# a light poster: the cable says what kind of link it is, a reported link speed widens it, the card border is the
# security colour of the last audit, and every real address is replaced before anything is written unless the
# caller asks for -Unredacted (that flag is the whole redaction switch: the map window always saves redacted)

function ConvertTo-SshLanSvgText([string]$Text) {
    if (-not $Text) { return '' }
    # characters XML has no place for (a device can call itself anything) would make the file unreadable
    return [System.Security.SecurityElement]::Escape(($Text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]', ''))
}

# one placeholder per real value, stable for the whole file: the same address is the same box every time it appears
function Resolve-SshLanSvgAddr([hashtable]$Map, [string]$Kind, [string]$Value) {
    if (-not $Value) { return '' }
    $isMac = $Kind -eq 'Mac'
    $store = if ($isMac) { $Map.MacH } else { $Map.IpH }
    if ($store.ContainsKey($Value)) { return $store[$Value] }
    if ($isMac) {
        $Map.MacN = [int]$Map.MacN + 1
        $out = '02:00:00:00:00:' + ([int]$Map.MacN).ToString('X2')
    } elseif ($Value -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') {
        # a tailnet address keeps a tailnet-looking placeholder (100.64.0.0/10), a LAN one the documentation range
        $Map.Ts = [int]$Map.Ts + 1
        $out = "100.64.0.$([int]$Map.Ts)"
    } else {
        $Map.Lan = [int]$Map.Lan + 1
        $out = "192.0.2.$([int]$Map.Lan)"
    }
    $store[$Value] = $out
    return $out
}

# what a cable looks like: kind of link first, reported speed second (100M..10G), so a thin line is a slow link
function Get-SshLanSvgCable($Edge, $NodesByKey) {
    $style = [string]$Edge.Style
    if ($style -eq 'internet') { return @{ Width = 2.2; Color = '#94A3B8'; Dash = '7 5'; Kind = 'internet' } }
    # blue = a login got in; red = tried, did not; gray = only a name, not tried
    if ($style -eq 'ssh') { return @{ Width = 2.2; Color = $(switch ("$($Edge.Proof)") { 'ok' { '#2563EB' } 'fail' { '#DC2626' } default { '#94A3B8' } }); Dash = '2 4'; Kind = 'ssh' } }
    $sp = 0
    foreach ($k in @([string]$Edge.From, [string]$Edge.To)) {
        $n = $NodesByKey[$k]
        if ($n -and $n.LinkSpeed) { $sp = [int]$n.LinkSpeed; break }
    }
    # if/elseif, not switch: switch keeps matching every later condition and would hand back an array of widths
    $w = if ($sp -ge 10000) { 7 } elseif ($sp -ge 2500) { 5.4 } elseif ($sp -ge 1000) { 4 } elseif ($sp -ge 100) { 2.4 } else { 2.8 }
    if ($style -eq 'wifi') { return @{ Width = [Math]::Max(2, $w - 0.6); Color = '#0E7490'; Dash = ''; Kind = 'wifi' } }
    return @{ Width = $w; Color = '#64748B'; Dash = ''; Kind = 'lan' }
}

function ConvertTo-SshLanMapSvg {
    param($Model, $Layout, [switch]$Unredacted, [string]$Version = '', [datetime]$Now = (Get-Date))
    if (-not $Model -or -not $Layout) { throw 'ไม่มีข้อมูลแผนผังให้บันทึก' }

    $red = @{ Lan = 0; Ts = 0; MacN = 0; IpH = @{}; MacH = @{} }
    # the one place an address becomes printable text
    # GetNewClosure captures the hashtable reference and the switch as they are now, so the closure never
    # reads a stale copy of them later (the same trap that bit $script: in .GetNewClosure() runspace code)
    $addr = {
        param($Kind, $Value)
        if ($Unredacted) { return [string]$Value }
        return (Resolve-SshLanSvgAddr $red $Kind ([string]$Value))
    }.GetNewClosure()
    $num = { param($v) ([double]$v).ToString('0.##', [Globalization.CultureInfo]::InvariantCulture) }
    # an address is never cut: half of one is no longer recognised and replaced below
    $cut = { param($s, $n) if (-not $s) { '' } elseif ($s.Length -le $n -or $s -match '^(\d{1,3}(\.\d{1,3}){3}|[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5})') { $s } else { $s.Substring(0, [Math]::Max(1, $n - 1)) + '…' } }
    $esc = { param($s) ConvertTo-SshLanSvgText ([string]$s) }
    $statusLine = { param($n)
        if ($n.Color -eq 'red') { '#B91C1C' } elseif ($n.Color -eq 'amber') { '#B45309' } elseif ($n.Color -eq 'green') { '#15803D' } else { '#CBD5E1' }
    }

    $nodes = @(@($Model.Nodes) + @($Model.Tailscale) | Where-Object { $_ })
    $byKey = @{}
    foreach ($n in $nodes) { $byKey[[string]$n.Key] = $n }
    $lanN = @($Model.Nodes | Where-Object { $_ }).Count
    $onN = @($Model.Nodes | Where-Object { $_ -and $_.Online }).Count
    $tsN = @($Model.Tailscale | Where-Object { $_ }).Count

    $pad = 26; $headH = 68; $footH = 88
    $W = [int]$Layout.Width + 2 * $pad
    $H = [int]$Layout.Height + $headH + $footH + $pad

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
    [void]$sb.AppendLine("<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"$W`" height=`"$H`" viewBox=`"0 0 $W $H`" font-family=`"Segoe UI, Leelawadee UI, sans-serif`">")
    [void]$sb.AppendLine("  <rect x=`"0`" y=`"0`" width=`"$W`" height=`"$H`" fill=`"#F7F8FA`"/>")

    # header: what this is, how much of it is live, and whether the addresses are real
    [void]$sb.AppendLine("  <text x=`"$pad`" y=`"36`" font-size=`"19`" font-weight=`"600`" fill=`"#111827`">SSH LAN · แผนผังเครือข่าย</text>")
    $sub = "$lanN เครื่องในวง LAN · ออนไลน์ $onN · Tailscale นอกวง $tsN · ข้อมูล ณ $($Now.ToString('yyyy-MM-dd HH:mm'))"
    if ($Version) { $sub = $sub + ' · v' + $Version }
    [void]$sb.AppendLine("  <text x=`"$pad`" y=`"57`" font-size=`"11.5`" fill=`"#6B7280`">$(& $esc $sub)</text>")
    $badge = if ($Unredacted) { 'ค่าเดิม (ไม่ได้เซ็นเซอร์)' } else { 'IP/MAC ถูกแทนที่ — ส่งต่อได้' }
    $badgeColor = if ($Unredacted) { '#B45309' } else { '#15803D' }
    $badgeW = 9 + 7 * $badge.Length
    [void]$sb.AppendLine("  <rect x=`"$($W - $pad - $badgeW)`" y=`"22`" width=`"$badgeW`" height=`"24`" rx=`"12`" fill=`"none`" stroke=`"$badgeColor`" stroke-width=`"1.2`"/>")
    [void]$sb.AppendLine("  <text x=`"$($W - $pad - $badgeW / 2)`" y=`"38`" font-size=`"11`" fill=`"$badgeColor`" text-anchor=`"middle`">$badge</text>")

    [void]$sb.AppendLine("  <g transform=`"translate($pad,$headH)`">")

    # cables first, so cards sit on top of them
    $trunk = @($Layout.Anchors.trunk)
    foreach ($seg in $trunk) {
        $pts = @($seg)
        if ($pts.Count -lt 2) { continue }
        $d = ($pts | ForEach-Object { "{0},{1}" -f (& $num $_[0]), (& $num $_[1]) }) -join ' '
        [void]$sb.AppendLine("    <polyline points=`"$d`" fill=`"none`" stroke=`"#475569`" stroke-width=`"4`" stroke-linecap=`"round`"/>")
    }
    foreach ($e in @($Layout.Edges)) {
        $c = Get-SshLanSvgCable $e $byKey
        $dash = if ($c.Dash) { " stroke-dasharray=`"$($c.Dash)`"" } else { '' }
        $alpha = if ($e.Online -eq $false) { " stroke-opacity=`"0.45`"" } else { '' }
        $pts = @($e.Points)
        if ($pts.Count -ge 2) {
            $d = ($pts | ForEach-Object { "{0},{1}" -f (& $num $_[0]), (& $num $_[1]) }) -join ' '
            [void]$sb.AppendLine("    <polyline points=`"$d`" fill=`"none`" stroke=`"$($c.Color)`" stroke-width=`"$(& $num $c.Width)`" stroke-linejoin=`"round`"$dash$alpha/>")
        } elseif ($null -ne $e.X1) {
            [void]$sb.AppendLine("    <line x1=`"$(& $num $e.X1)`" y1=`"$(& $num $e.Y1)`" x2=`"$(& $num $e.X2)`" y2=`"$(& $num $e.Y2)`" stroke=`"$($c.Color)`" stroke-width=`"$(& $num $c.Width)`"$dash$alpha/>")
        }
    }

    # group boxes (the group view draws tiles inside them)
    foreach ($g in @($Layout.Groups)) {
        [void]$sb.AppendLine("    <rect x=`"$(& $num $g.X)`" y=`"$(& $num $g.Y)`" width=`"$(& $num $g.W)`" height=`"$(& $num $g.H)`" rx=`"10`" fill=`"#FFFFFF`" stroke=`"#E5E7EB`"/>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($g.X + 12))`" y=`"$(& $num ($g.Y + 20))`" font-size=`"11`" font-weight=`"600`" fill=`"#374151`">$(& $esc $g.Label)</text>")
    }

    # the internet box and the tailnet box: the two anchors that are not devices
    $inet = $Layout.Anchors.internet
    if ($inet) {
        [void]$sb.AppendLine("    <rect x=`"$(& $num $inet.X)`" y=`"$(& $num $inet.Y)`" width=`"$(& $num $inet.W)`" height=`"$(& $num $inet.H)`" rx=`"8`" fill=`"#FFFFFF`" stroke=`"#94A3B8`" stroke-dasharray=`"7 5`"/>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($inet.X + $inet.W / 2))`" y=`"$(& $num ($inet.Y + $inet.H / 2 + 4))`" font-size=`"11.5`" fill=`"#475569`" text-anchor=`"middle`">INTERNET</text>")
    }
    $ts = $Layout.Anchors.tailscale
    if ($ts) {
        [void]$sb.AppendLine("    <rect x=`"$(& $num $ts.X)`" y=`"$(& $num $ts.Y)`" width=`"$(& $num $ts.W)`" height=`"$(& $num $ts.H)`" rx=`"10`" fill=`"#FFFFFF`" stroke=`"#A78BFA`" stroke-dasharray=`"6 5`"/>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($ts.X + 10))`" y=`"$(& $num ($ts.Y + 17))`" font-size=`"10.5`" font-weight=`"600`" fill=`"#6D28D9`" letter-spacing=`"0.6`">TAILSCALE</text>")
    }

    # one card per device: folder tab = name · kind, body = address · hostname, OS, then state
    foreach ($p in @($Layout.Places)) {
        $n = $byKey[[string]$p.Key]
        if (-not $n) { continue }
        $x = & $num $p.X; $y = & $num $p.Y; $w = [double]$p.W; $h = [double]$p.H
        $border = & $statusLine $n
        $kindLabel = if ($script:SshLanKinds -and $script:SshLanKinds[[string]$n.Kind]) { [string]$script:SshLanKinds[[string]$n.Kind] } else { [string]$n.Kind }
        $ipText = & $addr 'Ip' $n.Ip
        $name = & $cut ([string]$n.Label) 18
        $dash = if ($n.Online -eq $false) { ' stroke-dasharray="4 4"' } else { '' }
        $dot = if ($n.Online -ne $false) { '#15803D' } else { '#94A3B8' }

        if ($p.Small) {
            # a tailnet peer row inside its box
            [void]$sb.AppendLine("    <rect x=`"$x`" y=`"$y`" width=`"$(& $num $w)`" height=`"$(& $num $h)`" rx=`"5`" fill=`"#FAF5FF`" stroke=`"#DDD6FE`"/>")
            [void]$sb.AppendLine("    <circle cx=`"$(& $num ($p.X + 8))`" cy=`"$(& $num ($p.Y + 13))`" r=`"2.5`" fill=`"$dot`"/>")
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 16))`" y=`"$(& $num ($p.Y + 17))`" font-size=`"10.5`" fill=`"#3F3F46`">$(& $esc $name)</text>")
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + $w - 8))`" y=`"$(& $num ($p.Y + 17))`" font-size=`"9.5`" font-family=`"Consolas, monospace`" fill=`"#6D28D9`" text-anchor=`"end`">$(& $esc $ipText)</text>")
            continue
        }

        if ($p.Tile) {
            [void]$sb.AppendLine("    <rect x=`"$x`" y=`"$y`" width=`"$(& $num $w)`" height=`"$(& $num $h)`" rx=`"7`" fill=`"#FFFFFF`" stroke=`"$border`" stroke-width=`"1.4`"$dash/>")
            [void]$sb.AppendLine("    <circle cx=`"$(& $num ($p.X + $w - 9))`" cy=`"$(& $num ($p.Y + 9))`" r=`"3`" fill=`"$dot`"/>")
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 7))`" y=`"$(& $num ($p.Y + 20))`" font-size=`"10.5`" font-weight=`"600`" fill=`"#111827`">$(& $esc (& $cut ([string]$n.Label) 11))</text>")
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 7))`" y=`"$(& $num ($p.Y + 36))`" font-size=`"9`" font-family=`"Consolas, monospace`" fill=`"#2563EB`">$(& $esc $ipText)</text>")
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 7))`" y=`"$(& $num ($p.Y + 52))`" font-size=`"9`" fill=`"#6B7280`">$(& $esc (& $cut $kindLabel 12))</text>")
            continue
        }

        # folder tab, then the card
        $tabText = "$name · $kindLabel"
        $tabW = [Math]::Min($w, 12 + 6.4 * $tabText.Length)
        [void]$sb.AppendLine("    <path d=`"M $x $(& $num ($p.Y - 15)) h $(& $num ($tabW - 6)) q 6 0 6 6 v 9 h -$(& $num $tabW) z`" fill=`"#334155`"/>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 8))`" y=`"$(& $num ($p.Y - 3))`" font-size=`"9.5`" fill=`"#E5E7EB`">$(& $esc (& $cut $tabText 24))</text>")
        [void]$sb.AppendLine("    <rect x=`"$x`" y=`"$y`" width=`"$(& $num $w)`" height=`"$(& $num $h)`" rx=`"8`" fill=`"#FFFFFF`" stroke=`"$border`" stroke-width=`"1.6`"$dash/>")
        [void]$sb.AppendLine("    <circle cx=`"$(& $num ($p.X + 10))`" cy=`"$(& $num ($p.Y + 12))`" r=`"3.2`" fill=`"$dot`"/>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 18))`" y=`"$(& $num ($p.Y + 16))`" font-size=`"11.5`" font-weight=`"600`" fill=`"#111827`">$(& $esc $name)</text>")
        [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 8))`" y=`"$(& $num ($p.Y + 34))`" font-size=`"10`" font-family=`"Consolas, monospace`" fill=`"#2563EB`">$(& $esc $ipText)</text>")
        if ($n.Mac) {
            $macText = & $addr 'Mac' $n.Mac
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 8))`" y=`"$(& $num ($p.Y + 48))`" font-size=`"9`" font-family=`"Consolas, monospace`" fill=`"#94A3B8`">$(& $esc $macText)</text>")
        }
        $osText = if ($n.Os) { [string]$n.Os } else { 'ไม่ทราบ OS' }
        if ($n.Alias) { $osText = $osText + ' · ssh ' + [string]$n.Alias }
        [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 8))`" y=`"$(& $num ($p.Y + 66))`" font-size=`"9.5`" fill=`"#6B7280`">$(& $esc (& $cut $osText 20))</text>")
        $flags = @()
        if ($n.IsSelf) { $flags += 'เครื่องนี้' }
        if ([int]$n.Red -gt 0) { $flags += "$([int]$n.Red) สูง" }
        elseif ([int]$n.Amber -gt 0) { $flags += "$([int]$n.Amber) กลาง" }
        if ($n.SshState) { $flags += @{ both = 'SSH 2 ทาง'; out = 'SSH ได้'; half = 'SSH ทางเดียว'; fail = 'SSH ต่อไม่ได้'; unknown = 'SSH ยังไม่ลอง' }[[string]$n.SshState] }
        $flagText = $flags -join ' · '
        $flagColor = if ([int]$n.Red -gt 0) { '#B91C1C' } elseif ([int]$n.Amber -gt 0) { '#B45309' } else { '#6B7280' }
        if ($flagText) {
            [void]$sb.AppendLine("    <text x=`"$(& $num ($p.X + 8))`" y=`"$(& $num ($p.Y + 82))`" font-size=`"9`" fill=`"$flagColor`">$(& $esc (& $cut $flagText 20))</text>")
        }
    }

    [void]$sb.AppendLine('  </g>')

    # legend: what a line means, what a border means — the two things a reader cannot guess
    $ly = $headH + [int]$Layout.Height + 24
    [void]$sb.AppendLine("  <g transform=`"translate($pad,$ly)`">")
    $items = @(
        @{ W = 2.8; C = '#64748B'; D = ''; T = 'สาย LAN' },
        @{ W = 4; C = '#475569'; D = ''; T = 'แกนสาย' },
        @{ W = 2.2; C = '#2563EB'; D = '2 4'; T = 'SSH (หลักฐานล็อกอิน)' },
        @{ W = 2.2; C = '#94A3B8'; D = '7 5'; T = 'อินเทอร์เน็ต' },
        @{ W = 2.2; C = '#A78BFA'; D = '6 5'; T = 'Tailscale' }
    )
    $x = 0
    foreach ($it in $items) {
        $dashAttr = ''
        if ($it.D) { $dashAttr = ' stroke-dasharray="' + $it.D + '"' }
        [void]$sb.AppendLine("    <line x1=`"$x`" y1=`"6`" x2=`"$($x + 26)`" y2=`"6`" stroke=`"$($it.C)`" stroke-width=`"$($it.W)`"$dashAttr/>")
        [void]$sb.AppendLine("    <text x=`"$($x + 32)`" y=`"10`" font-size=`"10.5`" fill=`"#374151`">$(& $esc $it.T)</text>")
        $x += 42 + 6.2 * $it.T.Length
    }
    $x = 0
    [void]$sb.AppendLine("    <text x=`"$x`" y=`"38`" font-size=`"10.5`" fill=`"#374151`">ขอบการ์ด = ผลตรวจความปลอดภัย:</text>")
    $x += 150
    foreach ($pair in @(@('สูง', '#B91C1C'), @('กลาง', '#B45309'), @('ต่ำ', '#15803D'), @('ยังไม่ตรวจ', '#CBD5E1'))) {
        [void]$sb.AppendLine("    <rect x=`"$x`" y=`"28`" width=`"12`" height=`"12`" rx=`"3`" fill=`"none`" stroke=`"$($pair[1])`" stroke-width=`"1.5`"/>")
        [void]$sb.AppendLine("    <text x=`"$($x + 18)`" y=`"38`" font-size=`"10.5`" fill=`"#374151`">$(& $esc $pair[0])</text>")
        $x += 18 + 6.2 * $pair[0].Length + 14
    }
    $note = if ($Unredacted) { 'ไฟล์นี้มี IP/MAC จริง อย่าโพสต์สาธารณะ' } else { 'IP/MAC จริงถูกแทนที่ด้วย 192.0.2.x / 02:00:00:… · ความหนาเส้นแสดงความเร็วลิงก์เมื่อเครื่องรายงาน' }
    [void]$sb.AppendLine("    <text x=`"0`" y=`"62`" font-size=`"10`" fill=`"#6B7280`">$(& $esc $note)</text>")
    if ($Model.AuditTime) {
        [void]$sb.AppendLine("    <text x=`"0`" y=`"78`" font-size=`"10`" fill=`"#6B7280`">ตรวจความปลอดภัยล่าสุด $(& $esc ([string]$Model.AuditTime))</text>")
    }
    [void]$sb.AppendLine('  </g>')
    [void]$sb.AppendLine('</svg>')

    $svg = $sb.ToString()
    # last line of defence: whatever a name, a clash note or an evidence line carried in, no real address leaves here
    if (-not $Unredacted) {
        $svg = [regex]::Replace($svg, '\b\d{1,3}(?:\.\d{1,3}){3}\b', {
                param($m)
                if ($m.Value -match '^(192\.0\.2\.|100\.64\.0\.)') { return $m.Value }
                return (Resolve-SshLanSvgAddr $red 'Ip' $m.Value)
            })
        $svg = [regex]::Replace($svg, '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', {
                param($m)
                if ($m.Value -match '^(02[:-]){5}') { return $m.Value }
                return (Resolve-SshLanSvgAddr $red 'Mac' $m.Value)
            })
    }
    return $svg
}
