# swapping keys: the third page of the connect window (connect-ui.ps1). Shows this PC's public key to send (copy, or a .pub file),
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
            if ($k -eq 'user') { $v = [Uri]::UnescapeDataString($v); if (Test-SshLanUserName $v) { $meta.User = $v } }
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
    if ($Target -notmatch "^(?:($($script:SshLanUserRx))@)?([A-Za-z0-9][A-Za-z0-9.-]*)$") { throw 'ผู้ใช้@IP ไม่ถูกต้อง เช่น somchai@192.0.2.10' }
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

function Update-KeyInfo {
    $info = Find-Connect 'KeyInfo'
    $txt = (Find-Connect 'PasteBox').Text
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
        $box = Find-Connect 'TargetBox'
        if ($m.User -and (-not $box.Text.Trim() -or $box.Text -eq $script:KeyAutoTarget)) {
            $script:KeyAutoTarget = "$($m.User)@$($m.Ip)"
            $box.Text = $script:KeyAutoTarget
        }
    }
    # another key without an address: the one filled in for the key before it is not this machine's
    if (-not ($m -and $m.Ip) -and $script:KeyAutoTarget -and (Find-Connect 'TargetBox').Text -eq $script:KeyAutoTarget) { (Find-Connect 'TargetBox').Text = ''; $script:KeyAutoTarget = '' }
    $info.Text = $msg
}

# a key already on the clipboard (copied from the other machine) is ready in the box. Runs once this PC's own key is known,
# so its own key is never taken for someone else's
function Use-KeyFromClipboard {
    if ((Find-Connect 'PasteBox').Text.Trim()) { return }
    try {
        $clip = [Windows.Clipboard]::GetText()
        if (-not $clip) { return }
        $c = Find-SshLanKeyInText $clip
        $ownBlob = ($script:KeyOwn -split '\s+')[1]
        if ($c.Line -and (-not $ownBlob -or ($c.Line -split '\s+')[1] -ne $ownBlob)) {
            (Find-Connect 'PasteBox').Text = $clip.Trim()
            Set-ConnectStatus 'พบกุญแจในคลิปบอร์ด ใส่ให้แล้ว ตรวจชื่อเจ้าของแล้วกด "เพิ่มกุญแจนี้"' '#4ADE80'
        }
    } catch { }
}

# this PC's own public key (the pair is made on the first use) and its addresses: read in a worker the first time the page is opened
function Show-OwnKey {
    if ($script:KeyAsked) { return }
    $script:KeyAsked = $true
    (Find-Connect 'OwnKeyBox').Text = 'กำลังอ่านกุญแจของเครื่องนี้...'
    foreach ($b in 'BtnCopyOwn', 'BtnSaveOwn') { (Find-Connect $b).IsEnabled = $false }
    [void](Start-UiWork {
        $own = Get-SshLanOwnKey
        $line = Get-SshLanOwnKeyLine
        @{ Path = "$own.pub"; Line = $line; Bundle = (New-SshLanKeyBundle $line); Code = (Get-SshLanConfirmCode $line) }
    } @{} {
        param($j)
        if (-not $script:ConnectWin) { return }
        $r = $j.Result[-1]
        # not remembered as read: opening the page again tries again
        if (-not $r) { $script:KeyAsked = $false; (Find-Connect 'OwnKeyBox').Text = "อ่านกุญแจของเครื่องนี้ไม่ได้: $($j.Error)"; return }
        $script:KeyOwn = $r.Line; $script:KeyBundle = $r.Bundle
        (Find-Connect 'OwnKeyBox').Text = $r.Bundle
        (Find-Connect 'OwnKeyBox').ToolTip = "กุญแจเฉพาะของเครื่องนี้ที่โปรแกรมสร้างเอง ($($r.Path)) ไม่ใช่กุญแจ Git/Cloud และไม่เอากุญแจเครื่องอื่นมาใช้ร่วมกัน"
        (Find-Connect 'OwnCode').Text = 'รหัสตรวจ ' + $r.Code
        foreach ($b in 'BtnCopyOwn', 'BtnSaveOwn') { (Find-Connect $b).IsEnabled = $true }
        Use-KeyFromClipboard
    })
}

function Save-OwnKeyFile {
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = 'บันทึกกุญแจสาธารณะของเครื่องนี้ (ส่งไฟล์นี้ให้เครื่องนั้น)'
    $dlg.Filter = 'Public key (*.pub)|*.pub'
    $dlg.FileName = "$($env:COMPUTERNAME).pub"
    if ($dlg.ShowDialog($script:ConnectWin) -ne $true) { return }
    try {
        [IO.File]::WriteAllText($dlg.FileName, $script:KeyBundle + "`n", (New-Object Text.ASCIIEncoding))
        Set-ConnectStatus 'บันทึกแล้ว ส่งไฟล์นี้ให้เครื่องนั้นได้เลย (เป็นกุญแจสาธารณะ ปลอดภัยที่จะส่ง)' '#4ADE80'
        Start-Process explorer.exe -ArgumentList "/select,`"$($dlg.FileName)`""
    } catch { Set-ConnectStatus ('บันทึกไม่สำเร็จ: ' + $_.Exception.Message) '#F87171' }
}

function Open-PeerKeyFile {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'เลือกไฟล์กุญแจ .pub ที่ได้รับ'
    $dlg.Filter = 'Public key (*.pub)|*.pub|ทุกไฟล์|*.*'
    $dl = Join-Path $env:USERPROFILE 'Downloads'
    if (Test-Path -LiteralPath $dl) { $dlg.InitialDirectory = $dl }
    if ($dlg.ShowDialog($script:ConnectWin) -ne $true) { return }
    try {
        if ((Get-Item -LiteralPath $dlg.FileName).Length -gt 16384) { Set-ConnectStatus 'ไฟล์ใหญ่เกินไปสำหรับกุญแจ ตรวจว่าเลือกไฟล์ถูกต้อง' '#F87171'; return }
        $raw = [IO.File]::ReadAllText($dlg.FileName)
        # a private key never goes into the box
        if ($raw -match 'PRIVATE KEY') { Set-ConnectStatus 'ไฟล์นี้เป็นกุญแจส่วนตัว (private) ห้ามใช้ ให้เลือกไฟล์ที่ลงท้าย .pub' '#F87171'; return }
        (Find-Connect 'PasteBox').Text = $raw.Trim()
    } catch { Set-ConnectStatus ('อ่านไฟล์ไม่สำเร็จ: ' + $_.Exception.Message) '#F87171' }
}

function Initialize-KeyPage {
    (Find-Connect 'BtnCopyOwn').Add_Click({ Copy-Text $script:KeyBundle 'คัดลอกกุญแจของเครื่องนี้แล้ว วางส่งในแชทได้เลย' })
    (Find-Connect 'BtnSaveOwn').Add_Click({ Save-OwnKeyFile })
    (Find-Connect 'BtnPasteClip').Add_Click({
        try {
            $clip = [Windows.Clipboard]::GetText()
            if (-not $clip) { Set-ConnectStatus 'คลิปบอร์ดว่าง คัดลอกกุญแจที่ได้รับมาก่อน' '#F5C451'; return }
            if ($clip -match 'PRIVATE KEY') { Set-ConnectStatus 'นี่คือกุญแจส่วนตัว (private) ห้ามส่งหรือเพิ่ม' '#F87171'; return }
            (Find-Connect 'PasteBox').Text = $clip.Trim()
        } catch { Set-ConnectStatus 'อ่านคลิปบอร์ดไม่สำเร็จ ลองอีกครั้ง' '#F87171' }
    })
    (Find-Connect 'BtnBrowse').Add_Click({ Open-PeerKeyFile })
    (Find-Connect 'PasteBox').Add_TextChanged({ Update-KeyInfo })
    (Find-Connect 'BtnAdd').Add_Click({ Start-KeyExchange })
}

# the whole exchange: the key + the firewall for that IP, the ssh name, and a real test of the way out
function Start-KeyExchange {
    $r = Find-SshLanKeyInText (Find-Connect 'PasteBox').Text
    if ($r.Error) { Set-ConnectStatus $r.Error '#F87171'; [void](Find-Connect 'PasteBox').Focus(); return }
    $ownBlob = ($script:KeyOwn -split '\s+')[1]
    if ($ownBlob -and ($r.Line -split '\s+')[1] -eq $ownBlob) { Set-ConnectStatus 'นี่คือกุญแจของเครื่องนี้เอง ต้องวางกุญแจของเครื่องอื่นที่ได้รับมา' '#F87171'; return }
    # checked here, used in the worker (Resolve-SshLanKeyTarget lives in this file)
    try { $t = Resolve-SshLanKeyTarget (Find-Connect 'TargetBox').Text $r.Comment $r.Meta.HostName } catch { Set-ConnectStatus $_.Exception.Message '#F87171'; [void](Find-Connect 'TargetBox').Focus(); return }
    if (-not (Test-UiServer)) { Set-ConnectStatus 'เครื่องนี้ยังไม่มีตัวรับ SSH จึงยังให้เครื่องอื่นเข้ามาไม่ได้ กด "ติดตั้งและเปิดรับ SSH" ที่หน้าต่างหลักก่อน แล้วกดเพิ่มอีกครั้ง' '#F5C451'; return }
    if (-not (Test-AdminOrOffer 'เพิ่มกุญแจของเครื่องอื่น')) { return }
    $pick = [pscustomobject]@{ Line = $r.Line; Comment = $r.Comment; Ip = $r.Meta.Ip; Ts = $r.Meta.Ts; HostName = $r.Meta.HostName }
    Invoke-Logged {
        Add-Log "กำลังเพิ่มกุญแจของ $(if ($pick.Comment) { $pick.Comment } else { 'เครื่องอื่น' }) ..."
        # in: the other PC -> this PC (its key, and its IP let through the firewall when it sent one)
        Invoke-SshLanAddPeer -Line $pick.Line -Ip $pick.Ip -ExtraIp @($pick.Ts | Where-Object { $_ })
        Add-Log ' [✓] เพิ่มกุญแจของเครื่องนั้นแล้ว'
        $fw = Get-NetFirewallRule -Name sshd-lan -ErrorAction SilentlyContinue
        if ($fw) {
            $from = @(($fw | Get-NetFirewallAddressFilter).RemoteAddress | ForEach-Object { "$_" -replace '/255\.255\.255\.0$', '/24' -replace '/255\.255\.255\.255$', '/32' })
            Add-Log "  ไฟร์วอลล์อนุญาตให้เข้าจาก: $($from -join ', ')"
            if (-not $pick.Ip) { Add-Log "  (กุญแจนี้ไม่มี IP แนบมา ถ้าเครื่องนั้นไม่อยู่ในรายการ ให้เลือกวงบ้านแล้วกด 'เปิดรับ SSH' อีกครั้ง)" }
        }
        foreach ($x in @(Get-SshLanInboundWhy (Get-SshLanInboundFacts $pick.Ip))) { Add-Log " [!] $x" }
        # out: this PC -> the other PC, with this PC's own key, then prove it
        if ($t) {
            # the same identity note a pairing writes: the name belongs to that machine, so a later DHCP move
            # can be proven instead of guessed (the key is read now; empty when the machine is not answering yet)
            $hostKey = if ($pick.Ip) { Get-SshLanRemoteHostKey $pick.Ip 22 } else { '' }
            # a name that is taken, by another machine or by something of the person's own, is left alone
            $t.Alias = Get-SshLanFreeAlias $t.Alias $t.HostName $hostKey
            # another machine at an address that is known: asked before the old identity is written over
            $was = @((Get-SshLanPairedHosts).Values | Where-Object { $_.HostName -eq $t.HostName -and $_.HostKey })[0]
            if (-not (Confirm-SshLanHostKey $t.HostName "$($t.User)@$($t.HostName)" -Pin "$($was.HostKey)")) { throw "เพิ่มกุญแจขาเข้าแล้ว แต่ยังไม่ได้ตั้งขาออก เพราะ $($t.HostName) ไม่ใช่เครื่องเดิมที่จำไว้ ตรวจที่เครื่องนั้นก่อน" }
            Add-SshLanHostEntry $t.Alias $t.HostName $t.User (Get-SshLanOwnKey) '' $hostKey $pick.HostName
            Add-Log "  ตั้งชื่อเรียกของเครื่องนั้นแล้ว: $($t.Alias)"
            if ($hostKey) { Add-Log "     จำเครื่องนี้ด้วยกุญแจ $hostKey (ย้าย IP แล้วตามให้เอง)" }
            Add-Log "ตรวจขาออก (เครื่องนี้ → $($t.Alias)):"
            Test-SshLanReach $t.HostName $t.User $t.Alias
            $go = Test-SshLanLogin $t.Alias
            Save-SshLanLink $t.Alias @{ Ip = $t.HostName; Out = $(if ($go.Ok) { 'ok' } else { $go.Fault }); In = ''; Said = $go.Said }
            if ($go.Ok) {
                # their side has this PC's key as well: now the way back can be tried for real, from there
                $os = Get-SshLanPeerOs $t.HostName
                $Out.State = $(if (Enable-SshLanBack $t.Alias $t.HostName $os $pick.Line) { 'both' } else { 'out' })
            } else { $Out.State = 'waiting' }
            # a second way in, over Tailscale, when the other PC sent its Tailscale address
            if ($pick.Ts) {
                $conf = Join-Path $env:USERPROFILE '.ssh\config'; $own = Find-SshLanHostBlock ([IO.File]::ReadAllText($conf)) "$($t.Alias)-ts"
                if ($own -and -not (Test-SshLanOwnHostBlock $own.Value)) { Add-Log "  มีชื่อ $($t.Alias)-ts ที่คุณตั้งไว้เองใน ssh config จึงไม่เขียนทับ" }
                else { Add-SshLanHostEntry "$($t.Alias)-ts" $pick.Ts $t.User (Get-SshLanOwnKey) }
                Add-Log " [✓] ทางสำรองผ่าน Tailscale (ไม่ผ่านเราเตอร์): ssh $($t.Alias)-ts"
                if (-not $global:SshLanReachOk) {
                    # the route can only be tried when Tailscale here is connected
                    if (Get-SshLanOwnTailscaleIp) { Add-Log "ตรวจทางสำรอง ($($t.Alias)-ts):"; Test-SshLanReach $pick.Ts $t.User "$($t.Alias)-ts" }
                    else { Add-Log '  Tailscale บนเครื่องนี้ยังไม่เชื่อมต่อ จึงยังไม่ได้ทดสอบทางสำรอง (เปิด Tailscale แล้วใช้ ssh ชื่อ-ts ได้)' }
                }
            }
            if ($Out.State -eq 'waiting') { Add-Log '[!] ยังต่อกันไม่ครบ เหลืออีกฝั่ง: ที่เครื่องนั้นกด "เชื่อมเครื่องอื่น" > "ไม่ใช้รหัสผ่าน" วางกุญแจของเครื่องนี้ แล้วกดเพิ่ม โปรแกรมที่เครื่องนั้นจะลองให้ทั้งสองทาง' }
        } else {
            Add-Log 'ขาออก (เครื่องนี้ → เครื่องนั้น): ยังไม่ได้ตั้ง ใส่ ผู้ใช้@IP ของเครื่องนั้นในหน้าแลกกุญแจ หรือให้เครื่องนั้นส่งกุญแจที่มี IP แนบมาด้วย'
        }
    } @{ pick = $pick; t = $t } {
        param($j)
        if ($j.Error) { return }
        if ($script:ConnectWin) { (Find-Connect 'PasteBox').Text = ''; (Find-Connect 'TargetBox').Text = ''; 
            switch ($j.Out.State) {
                'both' { Set-ConnectStatus 'ต่อกันได้จริงทั้งสองทางแล้ว' '#4ADE80' }
                'out' { Set-ConnectStatus 'เครื่องนี้เข้าเครื่องนั้นได้แล้ว แต่ขากลับยังไม่ได้ ดูเหตุผลในหน้าผลลัพธ์ของหน้าต่างหลัก' '#F5C451' }
                'waiting' { Set-ConnectStatus 'เพิ่มกุญแจแล้ว เหลืออีกฝั่ง: ส่งกุญแจของเครื่องนี้ (ข้อ 1) ไปวางที่เครื่องนั้น แล้วกดเพิ่มที่นั่น' '#F5C451' }
                default { Set-ConnectStatus 'เพิ่มกุญแจแล้ว ดูรายละเอียดในหน้าผลลัพธ์ของหน้าต่างหลัก' '#4ADE80' }
            }
        }
        Start-MapRefresh @()
    }
}
