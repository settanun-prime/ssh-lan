# key exchange dialog: shows this PC's public key to send (copy, or a .pub file for a file-transfer app),
# and takes the other PC's public key (paste or file). Dot-sourced by app.ps1 after the main window exists.

# one public key line out of pasted text or a file; a private key is refused, never loaded
function Find-SshLanKeyInText([string]$Text) {
    if ("$Text" -match 'PRIVATE KEY') {
        return [pscustomobject]@{ Line = $null; Comment = ''; Error = 'นี่คือกุญแจส่วนตัว (private) ห้ามส่งหรือเพิ่ม ให้ใช้ไฟล์ที่ลงท้าย .pub เท่านั้น' }
    }
    $m = [regex]::Match("$Text", '(?m)^\s*(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp\d{3})[ \t]+([A-Za-z0-9+/=]+)(?:[ \t]+(\S+))?[ \t]*\r?$')
    if (-not $m.Success) {
        return [pscustomobject]@{ Line = $null; Comment = ''; Error = 'ไม่พบกุญแจ ต้องเป็นบรรทัดที่ขึ้นต้นด้วย ssh-ed25519 หรือ ssh-rsa' }
    }
    $comment = if ($m.Groups[3].Success) { $m.Groups[3].Value -replace '[^A-Za-z0-9@._-]', '-' } else { '' }
    $line = $m.Groups[1].Value + ' ' + $m.Groups[2].Value + $(if ($comment) { " $comment" } else { '' })
    try { [void][Convert]::FromBase64String($m.Groups[2].Value) } catch {
        return [pscustomobject]@{ Line = $null; Comment = ''; Error = 'กุญแจเสียหรือไม่ครบ (คัดลอกมาไม่ครบ) ขอให้ส่งมาใหม่' }
    }
    if (-not (Test-SshLanPublicKeyLine $line)) {
        return [pscustomobject]@{ Line = $null; Comment = ''; Error = 'รูปแบบกุญแจไม่ถูกต้อง' }
    }
    # optional second line from the sender: "# sshlan user=.. host=.. ip=.." (who and where to reach them).
    # Each field is checked on its own; a bad one is dropped, never used.
    $meta = [pscustomobject]@{ User = ''; HostName = ''; Ip = ''; Ts = '' }
    $mm = [regex]::Match("$Text", '(?m)^#[ \t]*sshlan[ \t]+(.+?)[ \t]*\r?$')
    if ($mm.Success) {
        foreach ($p in ($mm.Groups[1].Value -split '\s+')) {
            if ($p -notmatch '^(user|host|ip|ts)=(\S+)$') { continue }
            $k = $Matches[1]; $v = $Matches[2]
            if ($k -eq 'user' -and $v -match '^[A-Za-z0-9._-]{1,64}$') { $meta.User = $v }
            elseif ($k -eq 'host' -and $v -match '^[A-Za-z0-9-]{1,63}$') { $meta.HostName = $v }
            elseif ($k -eq 'ip' -and $v -match '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' -and (Test-SshLanPrivateIp $v)) {
                $parsed = $null
                if ([Net.IPAddress]::TryParse($v, [ref]$parsed)) { $meta.Ip = $v }
            } elseif ($k -eq 'ts' -and (Test-SshLanTailscaleAddress $v)) { $meta.Ts = $v }
        }
    }
    return [pscustomobject]@{ Line = $line; Comment = $comment; Meta = $meta; Error = $null }
}

# "user@host" or "host" -> user (falls back to the comment's user) and host; $null when it is not safe to use
function Resolve-SshLanKeyTarget([string]$Target, [string]$Comment, [string]$HostHint = '') {
    $Target = "$Target".Trim()
    if (-not $Target) { return $null }
    if ($Target -notmatch '^(?:([A-Za-z0-9._-]+)@)?([A-Za-z0-9][A-Za-z0-9.-]*)$') { throw 'ผู้ใช้@IP ไม่ถูกต้อง เช่น somchai@192.0.2.10' }
    $user = $Matches[1]
    $hostName = $Matches[2]
    if (-not $user -and $Comment -match '^([A-Za-z0-9._-]+)@') { $user = $Matches[1] }
    if (-not $user) { throw 'ใส่ชื่อผู้ใช้ด้วย เช่น somchai@192.0.2.10' }
    # name for "ssh <name>": the sender's computer name (from the bundle or the key comment), without our -ssh-lan tag
    $src = if ($HostHint) { $HostHint } elseif ($Comment -match '@([A-Za-z0-9._-]+)$') { $Matches[1] } else { '' }
    $alias = ($src.ToLower() -replace '-ssh-lan$', '' -replace '[^a-z0-9-]', '-').Trim('-')
    if (-not $alias) { $alias = $hostName }
    return [pscustomobject]@{ User = $user; HostName = $hostName; Alias = $alias }
}

function Set-KeyDialogStatus([string]$Text, [string]$Color = '#F5C451') {
    $s = $script:KeyDlg.FindName('KeyStatus')
    $s.Text = $Text
    $s.Foreground = New-Brush $Color
}

function Update-KeyDialogInfo {
    $d = $script:KeyDlg
    $info = $d.FindName('KeyInfo')
    $txt = $d.FindName('PasteBox').Text
    if (-not $txt.Trim()) { $info.Text = ''; return }
    $r = Find-SshLanKeyInText $txt
    if ($r.Error) { $info.Foreground = New-Brush '#F87171'; $info.Text = $r.Error; return }
    $info.Foreground = New-Brush '#4ADE80'
    $who = if ($r.Comment) { $r.Comment } else { '(ไม่มีชื่อกำกับ)' }
    $msg = "พบกุญแจของ $who  รหัสตรวจ $(Get-SshLanConfirmCode $r.Line)  (ให้เจ้าของเครื่องอ่านรหัสเทียบได้)"
    $m = $r.Meta
    if ($m -and $m.Ip) {
        $msg += "`nเมื่อกดเพิ่ม: เครื่อง $(if ($m.HostName) { $m.HostName } else { $m.Ip }) ($($m.Ip)) จะเข้าเครื่องนี้ได้ และไฟร์วอลล์เปิดให้เฉพาะ IP นี้"
        if ($m.Ts) { $msg += " และเปิดให้ที่อยู่ Tailscale $($m.Ts) ด้วย (ทางสำรองที่ไม่ผ่านเราเตอร์) ตรวจว่าตรงกับของเครื่องนั้นจริง" }
        # the sender's user@ip is what this PC will ssh to afterwards: fill it unless the person typed their own
        $box = $d.FindName('TargetBox')
        if ($m.User -and (-not $box.Text.Trim() -or $box.Text -eq $script:KeyDlgAutoTarget)) {
            $script:KeyDlgAutoTarget = "$($m.User)@$($m.Ip)"
            $box.Text = $script:KeyDlgAutoTarget
        }
    }
    $info.Text = $msg
}

# a key already on the clipboard (copied from the other machine) is ready in the box. Runs once this PC's own key is known,
# so its own key is never taken for someone else's
function Use-KeyFromClipboard {
    $d = $script:KeyDlg
    if ($d.FindName('PasteBox').Text.Trim()) { return }
    try {
        $clip = [Windows.Clipboard]::GetText()
        if ($clip) {
            $c = Find-SshLanKeyInText $clip
            $ownBlob = ($script:KeyDlgOwn -split '\s+')[1]
            if ($c.Line -and (-not $ownBlob -or ($c.Line -split '\s+')[1] -ne $ownBlob)) {
                $d.FindName('PasteBox').Text = $clip.Trim()
                Set-KeyDialogStatus 'พบกุญแจใน Clipboard ใส่ให้แล้ว ตรวจชื่อเจ้าของแล้วกด "เพิ่มกุญแจนี้"' '#4ADE80'
            }
        }
    } catch { }
}

# returns @{ Line; Comment; Target; Ip; HostName } when the user pressed "เพิ่มกุญแจนี้", otherwise $null
function Show-KeyExchangeDialog {
    $script:KeyDlgResult = $null; $script:KeyDlgAutoTarget = ''
    $res = [regex]::Match($markup, '(?s)<Window\.Resources>.*?</Window\.Resources>').Value
    $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ssh-lan-key.xaml'), [Text.Encoding]::UTF8).Replace('<!--RESOURCES-->', $res)
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($text))
    try { $script:KeyDlg = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Dispose() }
    $d = $script:KeyDlg
    if ($window.IsLoaded) { $d.Owner = $window }
    if ($window.Icon) { $d.Icon = $window.Icon }

    # this PC's own public key (the pair is made on the first use) and its addresses: read in a worker, the dialog opens at once
    $script:KeyDlgOwn = ''; $script:KeyDlgBundle = ''
    $d.FindName('OwnKeyBox').Text = 'กำลังอ่านกุญแจของเครื่องนี้...'
    foreach ($b in 'BtnCopyOwn', 'BtnSaveOwn') { $d.FindName($b).IsEnabled = $false }
    [void](Start-UiWork {
        $own = Get-SshLanOwnKey
        $line = (Get-Content -LiteralPath "$own.pub" -TotalCount 1).Trim()
        @{ Path = "$own.pub"; Line = $line; Bundle = (New-SshLanKeyBundle $line); Code = (Get-SshLanConfirmCode $line) }
    } @{} {
        param($j)
        $k = $script:KeyDlg
        if (-not $k) { return }
        $r = $j.Result[-1]
        if (-not $r) { $k.FindName('OwnKeyBox').Text = "สร้างกุญแจของเครื่องนี้ไม่ได้: $($j.Error)"; return }
        $script:KeyDlgOwn = $r.Line; $script:KeyDlgBundle = $r.Bundle
        $k.FindName('OwnKeyBox').Text = $r.Bundle
        $k.FindName('OwnCode').Text = 'รหัสตรวจ ' + $r.Code
        $k.FindName('OwnPath').Text = "กุญแจเฉพาะของเครื่องนี้ที่โปรแกรมสร้างเอง ($($r.Path)) ไม่ใช่กุญแจ Git/Cloud และไม่เอากุญแจเครื่องอื่นมาใช้ร่วมกัน"
        foreach ($b in 'BtnCopyOwn', 'BtnSaveOwn') { $k.FindName($b).IsEnabled = $true }
        Use-KeyFromClipboard
    })

    $d.FindName('BtnCopyOwn').Add_Click({
        try { [Windows.Clipboard]::SetText($script:KeyDlgBundle); Set-KeyDialogStatus 'คัดลอกกุญแจของเครื่องนี้แล้ว วางส่งใน Blip หรือแชทได้เลย' '#4ADE80' }
        catch { Set-KeyDialogStatus 'คัดลอกไม่สำเร็จ ลองอีกครั้ง' }
    })
    $d.FindName('BtnSaveOwn').Add_Click({
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Title = 'บันทึกกุญแจของเครื่องนี้ (ส่งไฟล์นี้ผ่าน Blip)'
        $dlg.Filter = 'Public key (*.pub)|*.pub'
        $dlg.FileName = "$($env:COMPUTERNAME).pub"
        if (-not $dlg.ShowDialog()) { return }
        try {
            [IO.File]::WriteAllText($dlg.FileName, $script:KeyDlgBundle + "`n", (New-Object Text.ASCIIEncoding))
            Start-Process explorer.exe -ArgumentList "/select,`"$($dlg.FileName)`""
            Set-KeyDialogStatus 'บันทึกแล้ว ส่งไฟล์นี้ผ่าน Blip ได้เลย (เป็นกุญแจสาธารณะ ปลอดภัยที่จะส่ง)' '#4ADE80'
        } catch { Set-KeyDialogStatus ('บันทึกไม่สำเร็จ: ' + $_.Exception.Message) '#F87171' }
    })
    $d.FindName('BtnPasteClip').Add_Click({
        try {
            $clip = [Windows.Clipboard]::GetText()
            if (-not $clip) { Set-KeyDialogStatus 'Clipboard ว่าง คัดลอกกุญแจที่ได้รับมาก่อน' ; return }
            $script:KeyDlg.FindName('PasteBox').Text = $clip.Trim()
        } catch { Set-KeyDialogStatus 'อ่าน Clipboard ไม่สำเร็จ' }
    })
    $d.FindName('BtnBrowse').Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = 'เลือกไฟล์กุญแจ .pub ที่ได้รับ'
        $dlg.Filter = 'Public key (*.pub)|*.pub|ทุกไฟล์|*.*'
        $dl = Join-Path $env:USERPROFILE 'Downloads'
        if (Test-Path -LiteralPath $dl) { $dlg.InitialDirectory = $dl }
        if (-not $dlg.ShowDialog()) { return }
        try {
            if ((Get-Item -LiteralPath $dlg.FileName).Length -gt 16384) { Set-KeyDialogStatus 'ไฟล์ใหญ่เกินไปสำหรับกุญแจ ตรวจว่าเลือกไฟล์ถูกต้อง' '#F87171'; return }
            $raw = [IO.File]::ReadAllText($dlg.FileName)
            # a private key never goes into the box
            if ($raw -match 'PRIVATE KEY') { Set-KeyDialogStatus 'ไฟล์นี้เป็นกุญแจส่วนตัว (private) ห้ามใช้ ให้เลือกไฟล์ที่ลงท้าย .pub' '#F87171'; return }
            $script:KeyDlg.FindName('PasteBox').Text = $raw.Trim()
        } catch { Set-KeyDialogStatus ('อ่านไฟล์ไม่สำเร็จ: ' + $_.Exception.Message) '#F87171' }
    })
    $d.FindName('PasteBox').Add_TextChanged({ Update-KeyDialogInfo })
    $d.FindName('BtnClose').Add_Click({ $script:KeyDlg.Close() })
    $d.FindName('BtnAdd').Add_Click({
        $dd = $script:KeyDlg
        $r = Find-SshLanKeyInText $dd.FindName('PasteBox').Text
        if ($r.Error) { Set-KeyDialogStatus $r.Error '#F87171'; return }
        $ownBlob = ($script:KeyDlgOwn -split '\s+')[1]
        if ($ownBlob -and ($r.Line -split '\s+')[1] -eq $ownBlob) { Set-KeyDialogStatus 'นี่คือกุญแจของเครื่องนี้เอง ต้องวางกุญแจของเครื่องอื่นที่ได้รับมา' '#F87171'; return }
        if (-not (Test-SshLanUiAdmin)) { Set-KeyDialogStatus 'ต้องเปิดโปรแกรมแบบผู้ดูแลก่อน (ปุ่ม "เปิดใหม่แบบผู้ดูแล") จึงจะเพิ่มกุญแจได้' '#F87171'; return }
        $t = $dd.FindName('TargetBox').Text.Trim()
        try { [void](Resolve-SshLanKeyTarget $t $r.Comment) } catch { Set-KeyDialogStatus $_.Exception.Message '#F87171'; return }
        $script:KeyDlgResult = [pscustomobject]@{ Line = $r.Line; Comment = $r.Comment; Target = $t; Ip = $r.Meta.Ip; Ts = $r.Meta.Ts; HostName = $r.Meta.HostName }
        $dd.Close()
    })

    [void]$d.ShowDialog()
    $out = $script:KeyDlgResult
    $script:KeyDlg = $null
    return $out
}

# the whole exchange, used by the main window and the map: dialog, key + firewall for that IP, ssh name, and a real test of the way out
function Start-KeyExchange {
    $pick = Show-KeyExchangeDialog
    if (-not $pick) { return }
    # checked here, used in the worker (Resolve-SshLanKeyTarget lives in this file)
    $t = Resolve-SshLanKeyTarget $pick.Target $pick.Comment $pick.HostName
    Invoke-Logged {
        Add-Log "กำลังเพิ่มกุญแจของ $(if ($pick.Comment) { $pick.Comment } else { 'เครื่องอื่น' }) ..."
        # in: the other PC -> this PC (its key, and its IP let through the firewall when it sent one)
        Invoke-SshLanAddPeer -Line $pick.Line -Ip $pick.Ip -ExtraIp @($pick.Ts | Where-Object { $_ })
        Add-Log ' [✓] ขาเข้า (เครื่องนั้น → เครื่องนี้): พร้อม เครื่องนั้นเข้าเครื่องนี้ได้ด้วยกุญแจของเขาเอง'
        $fw = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if ($fw) {
            $from = @(($fw | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" -replace '/255\.255\.255\.0$', '/24' -replace '/255\.255\.255\.255$', '/32' })
            Add-Log "  ไฟร์วอลล์อนุญาตให้เข้าจาก: $($from -join ', ')"
            if (-not $pick.Ip) { Add-Log "  (กุญแจนี้ไม่มี IP แนบมา ถ้าเครื่องนั้นไม่อยู่ในรายการ ให้เลือกวงบ้านแล้วกด 'เปิดรับ SSH' อีกครั้ง)" }
        }
        # out: this PC -> the other PC, with this PC's own key, then prove it
        if ($t) {
            # the same identity note a pairing writes: the name belongs to that machine, so a later DHCP move
            # can be proven instead of guessed (the key is read now; empty when the machine is not answering yet)
            $hostKey = if ($pick.Ip) { Get-SshLanRemoteHostKey $pick.Ip 22 } else { '' }
            Add-SshLanHostEntry $t.Alias $t.HostName $t.User (Get-SshLanOwnKey) '' $hostKey $pick.HostName
            Add-Log " [✓] ตั้งชื่อเรียกให้แล้ว: ที่เครื่องนี้พิมพ์  ssh $($t.Alias)"
            if ($hostKey) { Add-Log "     จำเครื่องนี้ด้วยกุญแจ $hostKey (ย้าย IP แล้วตามให้เอง)" }
            Add-Log "ตรวจขาออก (เครื่องนี้ → $($t.Alias)):"
            Test-SshLanReach $t.HostName $t.User $t.Alias
            # a second way in, over Tailscale, when the other PC sent its Tailscale address
            if ($pick.Ts) {
                Add-SshLanHostEntry "$($t.Alias)-ts" $pick.Ts $t.User (Get-SshLanOwnKey)
                Add-Log " [✓] ทางสำรองผ่าน Tailscale (ไม่ผ่านเราเตอร์): ssh $($t.Alias)-ts"
                if (-not $global:SshLanReachOk) {
                    # the route can only be tried when Tailscale here is connected
                    if (Get-SshLanOwnTailscaleIp) { Add-Log "ตรวจทางสำรอง ($($t.Alias)-ts):"; Test-SshLanReach $pick.Ts $t.User "$($t.Alias)-ts" }
                    else { Add-Log '  Tailscale บนเครื่องนี้ยังไม่เชื่อมต่อ จึงยังไม่ได้ทดสอบทางสำรอง (เปิด Tailscale แล้วใช้ ssh ชื่อ-ts ได้)' }
                }
            }
            Add-Log '  ถ้าขาออกยังไม่ผ่าน: ที่เครื่องนั้นกด "เพิ่มกุญแจเครื่องอื่น" แล้ววางกุญแจของเครื่องนี้ (ส่งผ่าน Blip) พอเพิ่มเสร็จ กดแลกกุญแจ/ตรวจใหม่ได้เลย'
        } else {
            Add-Log 'ขาออก (เครื่องนี้ → เครื่องนั้น): ยังไม่ได้ตั้ง ใส่ ผู้ใช้@IP ของเครื่องนั้นในหน้าต่างแลกกุญแจ หรือให้เครื่องนั้นส่งกุญแจที่มี IP แนบมาด้วย'
        }
    } @{ pick = $pick; t = $t }
}
