# Presses every button of the app on a real Windows and looks at what it did: in the firewall, the SSH server, the files, and on
# other Windows machines reached over the network (second-pc.ps1). Ends with a table of every button, and fails when one did not do
# its job, or when the app has a button this list does not know
param([Parameter(Mandatory)][string]$AppRoot, [string]$Shots = '')
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'this changes the PC it runs on: only for a throw-away build machine' }
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_DATA_DIR = Join-Path $env:RUNNER_TEMP 'sshlan-buttons'
$tmp = Join-Path $env:RUNNER_TEMP 'sshlan-out'; New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$env:SSHLAN_TEST_TS = Join-Path $tmp 'tailscale.log'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, UIAutomationProvider, UIAutomationTypes, 'System.Windows.Forms'
Add-Type -ReferencedAssemblies PresentationFramework, PresentationCore, WindowsBase, UIAutomationProvider, UIAutomationTypes, System.Xaml, System.Core, ([powershell].Assembly.Location) -TypeDefinition ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'press.cs')))
# the password of the other machines is typed by a small program ssh asks (the app opens a window for it and never sees it)
$askpass = Join-Path $tmp 'askpass.exe'
Add-Type -OutputType ConsoleApplication -OutputAssembly $askpass -TypeDefinition 'class A { static void Main() { System.Console.WriteLine(System.Environment.GetEnvironmentVariable("SSHLAN_TEST_PW")); } }'
$tsDir = Join-Path $env:ProgramFiles 'Tailscale'; New-Item -ItemType Directory -Force -Path $tsDir | Out-Null
Add-Type -OutputType ConsoleApplication -OutputAssembly (Join-Path $tsDir 'tailscale.exe') -TypeDefinition ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'tailscale-double.cs')))

$ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$one = '10.77.0.11'; $two = '10.77.0.12'; $three = '10.77.0.13'
$script:Rows = New-Object System.Collections.Generic.List[object]
$script:Known = @{}
function Note([string]$Screen, [string]$Button, [string]$Did, [string]$Result, [string]$Detail = '') { $script:Rows.Add([pscustomobject]@{ Screen = $Screen; Button = $Button; Did = $Did; Result = $Result; Detail = $Detail }); Write-Host "$Result | $Screen | $Button | $Did | $Detail" }
$script:Shot = {
    param($Win, $Name)
    if (-not $Shots -or -not $Win) { return }
    try {
        $v = $Win.Content; $b = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$v.ActualWidth), ([int]$v.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
        $b.Render($v); $e = New-Object Windows.Media.Imaging.PngBitmapEncoder; $e.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($b))
        $f = [IO.File]::Create((Join-Path $Shots "$Name.png")); try { $e.Save($f) } finally { $f.Close() }
    } catch { }
}

# --- what a step can do and look at ---
function Under($El, $Top) { while ($El) { if ([object]::ReferenceEquals($El, $Top)) { return $true }; $El = [Windows.Media.VisualTreeHelper]::GetParent($El) }; $false }
function Btn($El) {
    if (-not $El) { throw 'the button is not there' }
    # work shows its result page by itself: go back to the map the way a person does, by its tab
    if (-not $El.IsVisible -and (Find 'LogScroll').IsVisible -and (Under $El (Find 'MapHost'))) { Show-MainTab 'map'; $window.UpdateLayout() }
    if (-not $El.IsVisible) { throw 'the button cannot be seen' }
    if (-not $El.IsEnabled) { throw "the button is greyed out: $($El.ToolTip)" }
    [Press]::Button($El)
}
function Key($El, [string]$Name) {
    $a = [Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice, [Windows.PresentationSource]::FromVisual($El), 0, [Windows.Input.Key]$Name)
    $a.RoutedEvent = [Windows.Input.Keyboard]::PreviewKeyDownEvent; $El.RaiseEvent($a)
}
function LogText { @((Find 'LogList').Children | ForEach-Object { -join @($_.Inlines | ForEach-Object { $_.Text }) }) -join "`n" }
function Toast { if ((Find 'Toast').Visibility -eq 'Visible') { (Find 'ToastText').Text } else { '' } }
function Said([string]$Rx) { $t = "$(LogText)`n$(Toast)"; if ($t -notmatch $Rx) { throw "expected '$Rx', the app said: $(($t -split "`n" | Select-Object -Last 5) -join ' / ')" } }
function Want([bool]$Ok, [string]$Else) { if (-not $Ok) { throw $Else } }
function Quiet { -not $script:Busy -and -not $script:MapPs -and -not $script:MapBusy -and -not $script:InviteJob -and -not $script:MapDrawQ -and -not (Test-AuditBusy) -and -not ($script:MapSideQ -and $script:MapSideQ.Count) -and -not $script:UiLater.Count -and -not $script:LinkJob }
# (a single rule has no Count of its own in this PowerShell: always hand back a list)
function Rule([string]$Name) { ,@(Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue | Where-Object { "$($_.Enabled)" -eq 'True' }) }
function RuleFrom([string]$Name) { "$((Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue | Get-NetFirewallAddressFilter).RemoteAddress)" }
# what this PC started since the step began, newest first
function Started([string]$Exe) { @(Get-CimInstance Win32_Process -Filter "Name='$Exe'" | Where-Object { $_.CreationDate -ge $script:StepAt } | Sort-Object CreationDate -Descending) }
function EndAll([string]$Exe) { Started $Exe | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force } catch { } } }
function Decode([string]$Line) { if ($Line -match '-EncodedCommand\s+"?([A-Za-z0-9+/=]+)') { [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1])) } else { $Line } }
function Ask([string]$Target, [string]$Cmd = 'hostname') { ((Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', $Target, $Cmd) 20000 -WithError) -join ' ').Trim() }
# looks inside another machine, as the user the app logs in with there
$script:PcIp = @{ 'PC-ONE' = $one; 'PC-TWO' = $two; 'PC-THREE' = $three }
$script:PcAsk = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'LogLevel=ERROR', '-o', 'IdentitiesOnly=yes', '-i', (Join-Path $env:RUNNER_TEMP 'sshlan-test-key'))
# what the map says about the connection with a machine
function LinkOf([string]$Ip) { @($script:MapModel.Nodes | Where-Object { $_.Ip -eq $Ip })[0] }
# from another machine into this PC the way a person there does it: the name, nothing else
function Back([string]$Pc) { OnPc $Pc "ssh -n -o BatchMode=yes -o ConnectTimeout=8 $($env:COMPUTERNAME.ToLower()) hostname" }
function OnPcCall([string]$Ps) { 'powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + (ConvertTo-SshLanEncodedCommand ('$ProgressPreference="SilentlyContinue"; [Console]::OutputEncoding=[Text.Encoding]::UTF8; ' + $Ps)) }
function OnPc([string]$Pc, [string]$Ps, [int]$Ms = 60000) { (@(Invoke-SshLanNative $ssh ($script:PcAsk + @("peer@$($script:PcIp[$Pc])", (OnPcCall $Ps))) $Ms -WithError) -join "`n").Trim() }
function Control([string]$Text) { ,@(Kids (Find-Map 'SideControl') | Where-Object { $_ -is [Windows.Controls.Button] -and "$($_.Content)" -eq $Text }) }
function Kids($El) { for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($El); $i++) { $c = [Windows.Media.VisualTreeHelper]::GetChild($El, $i); $c; Kids $c } }
function Pick([string]$Ip) { $n = @($script:MapModel.Nodes | Where-Object { $_.Ip -eq $Ip })[0]; if (-not $n) { throw "$Ip is not on the map" }; Select-MapNode $n.Key; Show-SideTab 'acts' }
function AuditRow([int]$Port) { @((Find-Audit 'FindingGrid').ItemsSource | Where-Object { $_.PortText -eq "$Port" -and $_.Device.Note -eq 'เครื่องนี้' })[0] }
function SwitchRow([string]$Label) { @((Find-Audit 'FindingGrid').ItemsSource | Where-Object { $_.SwitchLabel -eq $Label -and $_.SwitchEnabled -and $_.Device.Note -eq 'เครื่องนี้' })[0] }
# the panel is filled a section at a time: press the undo button of the line that says $script:UndoText once it is there, then wait for the work
function UndoWhenThere {
    if (-not (Quiet)) { return $false }
    if (-not $script:UndoText) { return $true }
    foreach ($b in (Control 'ย้อน')) {
        $line = [Windows.Media.VisualTreeHelper]::GetParent($b)
        if ((@(Kids $line | Where-Object { $_ -is [Windows.Controls.TextBlock] } | ForEach-Object { $_.Text }) -join ' ') -match $script:UndoText) { $script:UndoText = ''; Btn $b; return $false }
    }
    return $false
}
function PressRow($Row) {
    if (-not $Row) { throw 'no such row' }
    $g = Find-Audit 'FindingGrid'; $g.ScrollIntoView($Row); $g.UpdateLayout()
    $b = @(Kids ($g.ItemContainerGenerator.ContainerFromItem($Row)) | Where-Object { $_ -is [Windows.Controls.Button] })[0]
    Btn $b
}
function OtherWindow([string]$Has) { foreach ($s in [Windows.PresentationSource]::CurrentSources) { $w = $s.RootVisual; if ($w -is [Windows.Window] -and $w.FindName($Has)) { return $w } } }

$steps = New-Object System.Collections.Generic.Queue[object]
# Screen, the button's name in the window, what is pressed, when it is over, what must be true then
function Step([string]$Screen, [string]$Button, [string]$Did, [scriptblock]$Do, [scriptblock]$Check, [scriptblock]$Until = { Quiet }, [int]$Max = 90, [bool]$Yes = $true, [string]$Text = '') {
    foreach ($b in $Button -split ',') { $script:Known[$b.Trim()] = $true }
    $steps.Enqueue(@{ Screen = $Screen; Button = $Button; Did = $Did; Do = $Do; Check = $Check; Until = $Until; Max = $Max; Yes = $Yes; Text = $Text })
}

# --- the main window ---
Step 'หน้าหลัก' '-' 'เปิดแอป สแกนรอบแรกเสร็จเอง' { } { Want (@($script:MapDevices).Count -gt 0) 'nothing found'; Want ((Find 'IpLine').Text -match '^\d+\.') 'no address in the header'; Want ([Windows.Controls.ToolTipService]::GetShowDuration((Find 'BtnTest')) -le 60000) 'a tooltip without an end stops every timer of the window (.NET 4.8.1)'; "$(@($script:MapDevices).Count) เครื่อง" } { $script:MapData -and (Quiet) } 120
Step 'หน้าหลัก' 'TabLog' 'ดูหน้าผลลัพธ์' { Btn (Find 'TabLog') } { Want ((Find 'LogScroll').IsVisible) 'the log is not showing' }
Step 'หน้าหลัก' 'TabMap' 'กลับมาที่แผนผัง' { Btn (Find 'TabMap') } { Want ((Find 'MapHost').IsVisible) 'the map is not showing' }
Step 'หน้าหลัก' 'BtnPrimary,SubnetBox' 'เปิดรับ SSH เฉพาะวงที่เลือก' { (Find 'SubnetBox').SelectedIndex = 0; $script:Cidr = ("$((Find 'SubnetBox').SelectedItem)" -split ' ')[0]; Btn (Find 'BtnPrimary') } {
    Want ((Get-Service sshd).Status -eq 'Running') 'sshd does not run'; Want ((Rule 'sshd-lan').Count -eq 1) 'no firewall rule'
    Want ((RuleFrom 'sshd-lan') -match [regex]::Escape(($script:Cidr -split '/')[0])) 'the rule is not for the chosen network'; 'sshd ทำงาน กฎไฟร์วอลล์มีข้อเดียว เฉพาะวงที่เลือก' }
Step 'หน้าหลัก' 'BtnTest' 'ทดสอบว่าเครื่องนี้พร้อม' { Btn (Find 'BtnTest') } { Said 'ล็อกอินด้วยกุญแจได้จริง'; Said 'ยังไม่มีเครื่องที่จับคู่ไว้'; 'ล็อกอินเข้าตัวเองด้วยกุญแจได้จริง และบอกว่ายังไม่มีเครื่องที่จับคู่' }
Step 'หน้าหลัก' 'BtnDiscover' 'กดแล้วตอบ ไม่' { Btn (Find 'BtnDiscover') } { Want (-not (LogText)) 'something was done anyway'; 'ไม่เปลี่ยนอะไร' } -Yes $false
Step 'หน้าหลัก' 'BtnDiscover' 'ให้เครื่องอื่นมองเห็น' { Btn (Find 'BtnDiscover') } { Want ("$((Get-NetConnectionProfile -InterfaceIndex (Get-NetIPAddress -IPAddress (Get-SshLanPrimaryLanIp)).InterfaceIndex).NetworkCategory)" -eq 'Private') 'the network is not Private'; Want ((Get-Service FDResPub).Status -eq 'Running') 'FDResPub does not run'; 'เครือข่ายเป็น Private บริการค้นหาทำงาน' }

# --- the map's toolbar ---
Step 'แผนผัง' 'BtnMapList' 'ดูเป็นตาราง' { Btn (Find-Map 'BtnMapList') } { Want ($script:MapGrid.IsVisible -and @($script:MapGrid.ItemsSource).Count) 'no table' ; "$(@($script:MapGrid.ItemsSource).Count) แถว" }
Step 'แผนผัง' 'RangeBox' 'พิมพ์ช่วง IP ผิด' { (Find-Map 'RangeBox').Text = '10.77.0.999'; Btn (Find-Map 'BtnMapScan') } { Said 'ช่วง IP ไม่ถูกต้อง'; Want ((Find-Map 'RangeBox').Tag -eq 'invalid') 'the box is not marked'; 'บอกว่าผิดทันที ไม่สแกน' }
Step 'แผนผัง' 'BtnMapScan,RangeBox' 'สแกนช่วงที่พิมพ์' { (Find-Map 'RangeBox').Text = '10.77.0.11-13'; Btn (Find-Map 'BtnMapScan') } {
    $got = @($script:MapDevices | Where-Object { $_.Online -and $_.Ports -contains 22 -and $_.Ports -contains 80 }); Want ($got.Count -eq 3) "found $($got.Count) of 3"; Want (@($script:MapDevices).Count -eq 3) 'machines outside the range'; Want (@($got | Where-Object { $_.Mac }).Count -eq 3) 'no MAC'; 'พบ 3 เครื่อง พร้อมพอร์ต 22 กับ 80 และ MAC' }
Step 'แผนผัง' 'RangeBox' 'กด Enter ในช่องช่วง IP' { (Find-Map 'RangeBox').Text = '10.77.0.11-12'; Key (Find-Map 'RangeBox') 'Return' } { Want (@($script:MapDevices | Where-Object Online).Count -eq 2) 'not two machines'; 'พบ 2 เครื่องในช่วง' }
Step 'แผนผัง' 'BtnMapScan' 'กด F5' { (Find-Map 'RangeBox').Text = '10.77.0.11-13'; Key $window 'F5' } { Want (@($script:MapDevices | Where-Object Online).Count -eq 3) 'not three machines'; 'สแกนใหม่ได้ 3 เครื่อง' }
Step 'แผนผัง' 'BtnExport' 'บันทึก CSV' { Btn (Find-Map 'BtnExport') } { $c = @(Import-Csv (Join-Path $tmp 'list.csv')); Want ($c.Count -eq 3 -and $c[0].Ip -match '^10\.77') 'the file is not right'; 'ไฟล์มี 3 แถว' } -Text (Join-Path $tmp 'list.csv')
Step 'แผนผัง' 'BtnMapGroup' 'ดูเป็นกลุ่ม' { Btn (Find-Map 'BtnMapGroup') } { Want ((Find-Map 'MapGroupBy').IsVisible -and $script:MapEls.Count -ge 3) 'no groups' }
Step 'แผนผัง' 'MapGroupBy' 'เลือกแบบจัดกลุ่มครบทุกแบบ' { $script:Seen = @(); foreach ($i in 0..((Find-Map 'MapGroupBy').Items.Count - 1)) { (Find-Map 'MapGroupBy').SelectedIndex = $i; $script:Seen += $script:MapGroupBy } } { Want (@($script:Seen | Select-Object -Unique).Count -eq (Find-Map 'MapGroupBy').Items.Count) 'the same grouping twice'; $script:Seen -join ', ' }
Step 'แผนผัง' 'BtnMapLink' 'ดูเส้นเชื่อม' { Btn (Find-Map 'BtnMapLink') } { Want ($script:MapView -eq 'link' -and $script:MapEls.Count -ge 3) 'no map' }
Step 'แผนผัง' 'MapZoom' 'ซูม 70%' { (Find-Map 'MapZoom').Value = 0.7 } { Want ([Math]::Abs((Find-Map 'MapScale').ScaleX - 0.7) -lt 0.01) 'the map did not shrink'; (Find-Map 'MapZoom').Value = 1 }
Step 'แผนผัง' 'BtnMapLegend' 'ดูความหมายของเส้นและสี' { Btn (Find-Map 'BtnMapLegend') } { $p = Find-Map 'MapLegendPop'; Want ($p.IsOpen -and $p.Child.ActualHeight -gt 100) 'no box, or an empty one'; $p.IsOpen = $false }
Step 'แผนผัง' 'BtnMapSvg' 'บันทึก SVG' { Btn (Find-Map 'BtnMapSvg') } { $s = [IO.File]::ReadAllText((Join-Path $tmp 'map.svg')); Want ($s -match '<svg' -and $s -notmatch '10\.77\.0\.') 'no picture, or it holds a real address'; 'ไฟล์เปิดได้ และไม่มี IP จริง' } -Text (Join-Path $tmp 'map.svg')

# --- one machine: not paired yet ---
Step 'แผงเครื่อง' '-' 'คลิกแถวในตาราง' { Btn (Find-Map 'BtnMapList'); $script:MapGrid.SelectedItem = @($script:MapGrid.ItemsSource | Where-Object { $_.Ip -eq $one })[0] } { Want ((Find-Map 'MapSide').IsVisible -and (Find-Map 'SideBody').Children.Count -gt 5) 'the panel is empty' }
Step 'แผงเครื่อง' 'SideTabActs' 'ไปหน้าสั่งงาน' { Btn (Find-Map 'SideTabActs') } { Want ((Find-Map 'BtnSideSsh').IsVisible) 'no actions' }
Step 'แผงเครื่อง' 'SideTabInfo' 'กลับหน้าข้อมูล' { Btn (Find-Map 'SideTabInfo') } { Want ((Find-Map 'SideBody').IsVisible) 'no facts' }
Step 'แผงเครื่อง' '-' 'ปุ่มคัดลอก IP' { $b = @(Kids (Find-Map 'SideBody') | Where-Object { $_ -is [Windows.Controls.Button] -and "$($_.Tag)" -eq $one })[0]; Btn $b } { Want ([Windows.Clipboard]::GetText() -eq $one) 'the clipboard holds something else' }
Step 'แผงเครื่อง' 'BtnSideDiagnose,SideUser' 'ตรวจการเชื่อมต่อก่อนจับคู่' { Pick $one; (Find-Map 'SideUser').Text = 'peer'; Btn (Find-Map 'BtnSideDiagnose') } { Said '2\. พอร์ต 22: เปิด'; Said "กด 'จับคู่'"; Want (-not (LinkOf $one).SshState) 'it already shows a connection'; 'บอกว่าเข้าไม่ได้เพราะยังไม่จับคู่ และให้กดจับคู่' }
Step 'แผงเครื่อง' 'SideUser' 'ใส่ชื่อผู้ใช้ผิดแบบ' { Show-MainTab 'map'; (Find-Map 'SideUser').Text = 'a b;c'; Btn (Find-Map 'BtnSideSsh') } { Said 'ใส่ชื่อผู้ใช้'; Want (-not (Started 'ssh.exe').Count) 'ssh was started'; (Find-Map 'SideUser').Text = 'peer' }
Step 'แผงเครื่อง' 'BtnWeb' 'เปิดหน้าเว็บของเครื่องนั้น' { Btn (Find-Map 'BtnWeb') } { Said 'เปิดหน้าเว็บของ 10\.77\.0\.11 แล้ว'; $w = OnPc 'PC-ONE' 'Get-Content C:\pc\web.log -Tail 3'; EndAll 'msedge.exe'; if ($w -match 'Mozilla') { 'เบราว์เซอร์เปิดหน้าของเครื่องนั้นจริง' } else { 'สั่งเปิดเบราว์เซอร์แล้ว' } } { (Quiet) -and ((Get-Date) - $script:StepAt).TotalSeconds -gt 12 }
Step 'แผงเครื่อง' 'BtnRdp' 'เครื่องนั้นไม่ได้เปิด Remote Desktop' { Btn (Find-Map 'BtnRdp') } { Said 'ไม่ตอบที่พอร์ต 3389'; Want (-not (Started 'mstsc.exe').Count) 'mstsc was opened anyway'; 'บอกเหตุผล ไม่เปิดหน้าต่างเปล่า' }
Step 'แผงเครื่อง' 'BtnShare' 'เครื่องนั้นไม่ได้แชร์ไฟล์' { Btn (Find-Map 'BtnShare') } { Said '(ไม่ตอบที่พอร์ต 445|เปิดไฟล์แชร์ของ)' }
Step 'แผงเครื่อง' 'BtnWake' 'ปลุกเครื่อง' { $script:Udp = [Net.Sockets.UdpClient]::new(9); $script:UdpGot = $script:Udp.ReceiveAsync(); Btn (Find-Map 'BtnWake') } {
    $mac = ((Get-MapNode $script:MapSelected).Mac -replace '-', ''); $ok = $script:UdpGot.Wait(3000); $b = if ($ok) { [BitConverter]::ToString($script:UdpGot.Result.Buffer) -replace '-', '' }; $script:Udp.Close()
    Want ($ok -and $b -eq ('FF' * 6 + $mac * 16)) 'the packet did not arrive, or it is not for this machine'; 'แพ็กเก็ตปลุกออกจริง และเป็น MAC ของเครื่องนั้น' }
Step 'แผงเครื่อง' 'SideKind' 'ตั้งชนิดเป็นเซิร์ฟเวอร์' { Show-SideTab 'info'; $k = Find-Map 'SideKind'; $k.SelectedItem = @($k.Items | Where-Object { $_.Tag -eq 'server' })[0] } { Want ((Get-MapNode $script:MapSelected).Kind -eq 'server') 'the map does not show it'; Want ((Get-SshLanDeviceKinds)[$script:MapSelected] -eq 'server') 'it was not saved' }
Step 'แผงเครื่อง' 'SideKind' 'คืนเป็นอัตโนมัติ' { $k = Find-Map 'SideKind'; $k.SelectedItem = @($k.Items | Where-Object { $_.Tag -eq '' })[0] } { Want (-not (Get-SshLanDeviceKinds)[$script:MapSelected]) 'still set' }
Step 'แผงเครื่อง' 'BtnSideTs' 'ผูกกับเครื่องใน Tailscale (รายชื่อจำลอง)' { Show-SideTab 'acts'; Btn (Find-Map 'BtnSideTs') } { Want ((Get-SshLanTsLinks).Values -contains 'test-pc') 'the link was not saved'; 'เลือกจากหน้าต่างรายชื่อ บันทึกแล้ว' } {
    $w = OtherWindow 'PickList'; if ($w -and -not $script:Picked) { $script:Picked = $true; $l = $w.FindName('PickList'); $l.SelectedItem = @($l.ItemsSource | Where-Object { $_.Name -eq 'test-pc' })[0]; Btn $w.FindName('PickOk') }; $script:Picked -and -not $w -and (Quiet) }
Step 'แผงเครื่อง' 'BtnSideTs' 'เลิกผูก' { Btn (Find-Map 'BtnSideTs') } { Want (-not (Get-SshLanTsLinks).Count) 'still linked' }

# --- connect: a password, once ---
$typed = { $env:SSH_ASKPASS = $askpass; $env:SSH_ASKPASS_REQUIRE = 'force' }
$untyped = { $env:SSH_ASKPASS = $null; $env:SSH_ASKPASS_REQUIRE = $null }
Step 'เชื่อมเครื่องอื่น' 'BtnSidePair,ConTabPassword' 'เปิดจากแผงเครื่อง ช่องถูกเติมให้' { Pick $one; (Find-Map 'SideUser').Text = 'peer'; Btn (Find-Map 'BtnSidePair') } { Want ((Find-Connect 'PairBox').IsVisible -and (Find-Connect 'PairBox').Text -eq "peer@$one") 'the box is not filled in' }
Step 'เชื่อมเครื่องอื่น' 'PairBox' 'พิมพ์ผิดแบบแล้วกด Enter' { (Find-Connect 'PairBox').Text = 'peer 10'; Key (Find-Connect 'PairBox') 'Return' } { Want ((Find-Connect 'PairNote').IsVisible) 'nothing said'; Want (-not (LogText)) 'something was started' }
Step 'เชื่อมเครื่องอื่น' 'PairList' 'กดชื่อเครื่องที่พบ' { $b = @(Kids (Find-Connect 'PairList') | Where-Object { $_ -is [Windows.Controls.Button] -and $_.Tag -eq $one })[0]; Btn $b } { Want ((Find-Connect 'PairBox').Text -match "@$([regex]::Escape($one))$") 'the box did not change' }
Step 'เชื่อมเครื่องอื่น' 'BtnPair' 'รหัสผ่านผิด' { $script:Pw = $env:SSHLAN_TEST_PW; $env:SSHLAN_TEST_PW = 'wrong'; & $typed; (Find-Connect 'PairBox').Text = "peer@$one"; Btn (Find-Connect 'BtnPair') } { $env:SSHLAN_TEST_PW = $script:Pw; Said 'ไม่สำเร็จ'; Want ((Find-Connect 'PairNote').IsVisible) 'the reason is not in the window' ; 'บอกเหตุผลในหน้าต่างเดิม' }
Step 'เชื่อมเครื่องอื่น' 'BtnPair,PairBoth' 'จับคู่สองทางด้วยรหัสผ่านครั้งเดียว' {
    # over there this PC's address still carries the identity of an earlier machine, as after a reinstall
    OnPc 'PC-ONE' "`$null = mkdir -Force `$env:USERPROFILE\.ssh; Add-Content `$env:USERPROFILE\.ssh\known_hosts '10.77.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'" | Out-Null
    & $typed; (Find-Connect 'PairBoth').IsChecked = $true; Btn (Find-Connect 'BtnPair') } {
    & $untyped; Want ((Ask 'pc-one') -eq 'PC-ONE') "ssh pc-one: $(Ask 'pc-one')"
    # exactly what the window tells the person to type over there, nothing added to help it
    Said 'ขากลับ.*ใช้ได้'; $type = [regex]::Match((LogText), 'ที่เครื่องนั้นพิมพ์\s+ssh (\S+)').Groups[1].Value; Want ($type -eq $env:COMPUTERNAME.ToLower()) "it tells them to type ssh $type"
    $back = Back 'PC-ONE'; Want ((LinkOf $one).SshState -eq 'both') "the map says: $((LinkOf $one).SshText) $((LinkOf $one).SshWhy)"
    Want ($back -match [regex]::Escape($env:COMPUTERNAME)) "from PC-ONE back into this PC: $back"; 'ssh pc-one เข้าได้ด้วยกุญแจ และเครื่องนั้นเข้ากลับมาได้' }
Step 'แผงเครื่อง' 'BtnSideSsh' 'เปิด SSH' { Pick $one; Btn (Find-Map 'BtnSideSsh') } {
    $s = @(Started 'ssh.exe' | Where-Object { $_.CommandLine -match 'pc-one' }); $c = @(Get-NetTCPConnection -RemoteAddress $one -RemotePort 22 -State Established -ErrorAction SilentlyContinue); $script:Shells = @(Started 'powershell.exe' | ForEach-Object { "$((Decode $_.CommandLine))".Split("`n")[0] }) -join ' ; '; EndAll 'ssh.exe'; Started 'powershell.exe' | Where-Object { (Decode $_.CommandLine) -match 'pc-one' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Want ($s.Count -and $c.Count) "windows $($s.Count), connections $($c.Count), looked after $([int]$script:SshLook) s, shells: $($script:Shells)"; 'หน้าต่าง SSH เปิดและต่อเข้าเครื่องนั้นอยู่' } {
    # a new PowerShell window takes a while on a busy machine: looked at until it is in, a minute at most
    $script:SshLook = ((Get-Date) - $script:StepAt).TotalSeconds; (Quiet) -and $script:SshLook -gt 9 -and ($script:SshLook -gt 60 -or @(Get-NetTCPConnection -RemoteAddress $one -RemotePort 22 -State Established -ErrorAction SilentlyContinue).Count) }
Step 'แผงเครื่อง' 'BtnSideDiagnose' 'ตรวจและซ่อม: ต่อกันได้อยู่แล้ว' { Btn (Find-Map 'BtnSideDiagnose') } { Said 'เข้าได้จริงด้วยกุญแจ'; Said 'ขากลับ.*ใช้ได้' }

# --- the ways two machines stop reaching each other: the app must say so, say why, and put right what it can ---
$script:Keys = 'C:\ProgramData\ssh\administrators_authorized_keys'
Step 'ต่อกันไม่ได้' 'BtnMapScan' 'เครื่องนั้นลบกุญแจของเครื่องนี้' {
    OnPc 'PC-ONE' "Copy-Item $($script:Keys) C:\pc\keys.bak; `$own = '$((Get-SshLanOwnKeyLine).Split(' ')[1])'; `$l = @(Get-Content $($script:Keys) | Where-Object { `$_ -notmatch [regex]::Escape(`$own) }); [IO.File]::WriteAllLines('$($script:Keys)', [string[]]`$l)" | Out-Null
    # as if the last answer were hours old, so the scan asks again
    Remove-Item (Get-SshLanLinksPath) -ErrorAction SilentlyContinue; Show-MainTab 'map'; Btn (Find-Map 'BtnMapScan') } {
    $n = LinkOf $one; Want ($n.SshState -eq 'fail' -and $n.SshWhy -match 'ไม่รับกุญแจ') "the map says: $($n.SshText) $($n.SshWhy)"; Want ((Find-Map 'MapStatus').Text -match 'SSH มีปัญหา' -or @((Find-Map 'MapStatus').Inlines | Where-Object { $_.Text -match 'SSH มีปัญหา' }).Count) 'the line above the map says nothing'
    Pick $one; Want (@(Kids (Find-Map 'SideChips') | Where-Object { $_ -is [Windows.Controls.TextBlock] -and $_.Text -eq 'SSH ต่อไม่ได้' }).Count -eq 1) 'the panel does not say so'; 'แผนผังขึ้นว่าต่อไม่ได้ พร้อมเหตุผล ไม่ขึ้นว่าต่อแล้ว' } -Max 120
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'บอกว่าติดที่กุญแจ และต้องทำอะไร' { Btn (Find-Map 'BtnSideDiagnose') } { Said 'ไม่รับกุญแจ'; Said 'จับคู่'; OnPc 'PC-ONE' "[IO.File]::WriteAllBytes('$($script:Keys)', [IO.File]::ReadAllBytes('C:\pc\keys.bak'))" | Out-Null; Want ((Ask 'pc-one') -eq 'PC-ONE') 'the key was not put back' }
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'ไฟร์วอลล์ของเครื่องนี้ไม่รู้จักที่อยู่ของเครื่องนั้น ตอบ ไม่' {
    $script:Fw1 = @{}; foreach ($p in Get-NetFirewallProfile) { $script:Fw1[$p.Name] = "$($p.Enabled)" }; Set-NetFirewallProfile -All -Enabled True; Set-NetFirewallRule -Name sshd-lan -RemoteAddress $script:Cidr
    Show-MainTab 'map'; Btn (Find-Map 'BtnSideDiagnose') } { Said 'ไฟร์วอลล์ของเครื่องนี้ไม่ให้เครื่องนั้นเข้า'; Want ((RuleFrom 'sshd-lan') -notmatch [regex]::Escape($one)) 'it was changed anyway'; Want ((LinkOf $one).SshState -eq 'half') "the map says: $((LinkOf $one).SshText)"; 'บอกว่าขากลับติดที่ไฟร์วอลล์ และไม่แก้ถ้าไม่ได้รับอนุญาต' } -Yes $false -Max 120
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'กดซ่อมแล้วตอบ ใช่ ต่อกลับมาได้' { Show-MainTab 'map'; Btn (Find-Map 'BtnSideDiagnose') } { Want ((RuleFrom 'sshd-lan') -match [regex]::Escape($one)) "the firewall lets in: $(RuleFrom 'sshd-lan')"; $b = Back 'PC-ONE'; Want ($b -match $env:COMPUTERNAME) "from PC-ONE: $b"; Want ((LinkOf $one).SshState -eq 'both') "the map says: $((LinkOf $one).SshText)"; 'เพิ่มเฉพาะที่อยู่นั้น แล้วเครื่องนั้นเข้ามาได้จริง โดยไฟร์วอลล์เปิดอยู่' } -Max 120
Step 'ต่อกันไม่ได้' 'BtnPrimary' 'เปิดรับ SSH ซ้ำ เครื่องที่จับคู่ไว้ยังเข้าได้' { Btn (Find 'BtnPrimary') } { $b = Back 'PC-ONE'; foreach ($p in $script:Fw1.Keys) { Set-NetFirewallProfile -Name $p -Enabled $script:Fw1[$p] }; Want ($b -match $env:COMPUTERNAME) "from PC-ONE: $b / the firewall lets in: $(RuleFrom 'sshd-lan')" }
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'เครื่องนี้ปิดรับ SSH อยู่' { Stop-Service sshd -Force; Show-MainTab 'map'; Pick $one; Btn (Find-Map 'BtnSideDiagnose') } { Start-Service sshd; Said 'เครื่องนี้ปิดรับ SSH อยู่'; Said 'เปิดรับ SSH' } -Max 120
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'ที่อยู่นี้เคยเป็นของเครื่องอื่น' {
    $k = Join-Path $env:USERPROFILE '.ssh\known_hosts'; [IO.File]::WriteAllText($k, "$one ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA`n"); Show-MainTab 'map'; Btn (Find-Map 'BtnSideDiagnose') } { Said 'ตรงกับตอนจับคู่'; Want ((Ask 'pc-one') -eq 'PC-ONE') "ssh pc-one: $(Ask 'pc-one')"; 'ที่อยู่นี้เคยเป็นของเครื่องอื่น แต่เครื่องที่จับคู่ไว้ตรงตัว จึงแก้ให้เองโดยไม่ถาม' } -Max 120
Step 'ต่อกันไม่ได้' 'BtnSideDiagnose' 'เครื่องนั้นลงใหม่ ตัวตนไม่ตรงกับตอนจับคู่ ถามก่อน' {
    $k = Join-Path $env:USERPROFILE '.ssh\known_hosts'; [IO.File]::WriteAllText($k, "$one ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA`n")
    $c = Join-Path $env:USERPROFILE '.ssh\config'; [IO.File]::WriteAllText($c, ([IO.File]::ReadAllText($c) -replace 'hostkey=\S+', "hostkey=SHA256:$('A' * 43)")); Show-MainTab 'map'; Btn (Find-Map 'BtnSideDiagnose') } { Said 'ไม่ใช่ตัวเดิมที่จำไว้'; Said 'จำรหัสใหม่'; Want ((Ask 'pc-one') -eq 'PC-ONE') "ssh pc-one: $(Ask 'pc-one')"; Want ((LinkOf $one).SshState -eq 'both') "the map says: $((LinkOf $one).SshText)" } -Max 120
Step 'หน้าหลัก' 'BtnTest' 'ทดสอบทุกเครื่องที่จับคู่' { Btn (Find 'BtnTest') } { Said 'pc-one'; Said 'ขาไป: ลองเข้าจริงแล้ว ใช้ได้'; Said 'ขากลับ: ลองเข้าจริงแล้ว ใช้ได้'; Said 'เข้าได้จริงครบ' } -Max 120
Step 'แผงเครื่อง' '-' 'กลับมาที่เครื่องแรก' { Show-MainTab 'map'; Pick $one } { Want (Find-Map 'CmdBox').IsVisible 'not the actions' }

Step 'แผงเครื่อง' 'BtnRun,CmdBox' 'รัน hostname' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'hostname'; Btn (Find-Map 'BtnRun') } { Said 'PC-ONE'; Said 'รันบน (pc-one|peer@10\.77\.0\.11) เสร็จ' }
Step 'แผงเครื่อง' 'CmdBox' 'กด Enter ในช่องคำสั่ง' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'whoami'; Key (Find-Map 'CmdBox') 'Return' } { Said 'pc-one.peer' }
Step 'แผงเครื่อง' 'BtnRun' 'คำสั่งที่มีเครื่องหมายคำพูด' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'dir /b "C:\Program Files\Common Files"'; Btn (Find-Map 'BtnRun') } { Said 'เสร็จ'; Want ((LogText) -notmatch 'File Not Found') 'the quotes were lost' }
Step 'แผงเครื่อง' 'BtnRun' 'คำสั่งที่ไม่มีอยู่' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'no-such-command'; Btn (Find-Map 'BtnRun') } { Said 'จบด้วยรหัส \d+' }
Step 'หน้าหลัก' 'BtnStop' 'หยุดคำสั่งที่ไม่ยอมจบ' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'ping -t 127.0.0.1'; $script:StopAt = $null; Btn (Find-Map 'BtnRun') } { Said 'หยุดแล้ว'; Want ($script:StopMs -lt 5000) "took $($script:StopMs) ms"; "หยุดใน $([int]$script:StopMs) ms" } {
    if (-not $script:StopAt -and ((Get-Date) - $script:StepAt).TotalSeconds -gt 6) { $script:StopAt = Get-Date; Btn (Find 'BtnStop') }; if ($script:StopAt -and (Quiet)) { if (-not $script:StopMs) { $script:StopMs = ((Get-Date) - $script:StopAt).TotalMilliseconds }; $true } }
Step 'หน้าหลัก' '-' 'กดซ้ำตอนงานยังไม่เสร็จ' { Show-MainTab 'map'; (Find-Map 'CmdBox').Text = 'ping -n 4 127.0.0.1'; Btn (Find-Map 'BtnRun'); [void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Background, [Action]{ Invoke-Logged { Add-Log 'another job' } }) } { Said 'กำลังทำงานก่อนหน้าอยู่'; Want ((LogText) -notmatch 'another job') 'the second one ran too' }

# --- connect: an invite link, opened on a machine that has nothing yet ---
Step 'เชื่อมเครื่องอื่น' 'BtnConnect,ConTabInvite' 'เปิดหน้าต่าง' { if ($script:ConnectWin) { $script:ConnectWin.Close() }; Btn (Find 'BtnConnect') } { Want ((Find-Connect 'BtnInvite').IsVisible) 'not the invite page' }
Step 'เชื่อมเครื่องอื่น' 'BtnInvite,InviteKeyOnly' 'สร้างลิงก์เชิญ' { (Find-Connect 'InviteKeyOnly').IsChecked = $true; Btn (Find-Connect 'BtnInvite') } { Want ((Find-Connect 'InvitePanel').IsVisible -and $script:Invite) 'no link'; Want ((Rule 'sshlan-invite').Count -eq 1) 'no firewall rule'; $script:Link = (Find-Connect 'InviteUrl').Text }
Step 'เชื่อมเครื่องอื่น' 'BtnCopyInvite' 'คัดลอกลิงก์' { Btn (Find-Connect 'BtnCopyInvite') } { Want ([Windows.Clipboard]::GetText() -eq $script:Link) 'not the link' }
Step 'เชื่อมเครื่องอื่น' 'BtnCopyCmd,InviteCmd' 'คัดลอกคำสั่งสำหรับ Win + R แล้วลองรัน' { Btn (Find-Connect 'BtnCopyCmd') } {
    $c = [Windows.Clipboard]::GetText(); Want ($c -match '^cmd /c curl ' -and $c.Length -lt 255) "not a command for Win + R ($($c.Length) letters)"
    $r = OnPc 'PC-ONE' "`$env:SSHLAN_DRYRUN = '1'; `$p = Start-Process cmd.exe -ArgumentList '$($c.Substring(4).Replace(([Uri]$script:Link).Host, '10.77.0.1'))' -NoNewWindow -Wait -PassThru; `"code `$(`$p.ExitCode)`"" 120000
    Want ($r -match 'code 0' -and $r -match (Find-Connect 'InviteCode').Text) "it said: $r"; 'โหลดและเริ่มชุดติดตั้งได้จริง รหัสตรงกับหน้าจอนี้ (ลองแบบไม่ติดตั้ง)' } -Max 150
Step 'เชื่อมเครื่องอื่น' 'BtnCopySh' 'คัดลอกคำสั่งสำหรับ Linux/macOS' { Btn (Find-Connect 'BtnCopySh') } { Want ([Windows.Clipboard]::GetText() -match '^curl -fsS http://\S+join\.sh \| sh$') 'not the command' }
Step 'เชื่อมเครื่องอื่น' 'BtnInvite' 'เครื่องใหม่เปิดลิงก์แล้วติดตั้งเอง' {
    # downloaded a second time, so with a space and brackets in its name
    # (these machines sit behind this PC, so they reach it at the address of their own network; at home there is only one)
    $mine = ([Uri]$script:Link).Host
    $go = "Set-Location `$env:TEMP; curl.exe -fsS -o 'join (1).cmd' '$($script:Link.Replace($mine, '10.77.0.1'))'; `$t = [IO.File]::ReadAllText(`"`$pwd\join (1).cmd`").Replace('$mine', '10.77.0.1'); [IO.File]::WriteAllText(`"`$pwd\join (1).cmd`", `$t); 'y' | & `"`$env:TEMP\join (1).cmd`""
    $script:Join = Start-Process $ssh -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $tmp 'join2.txt') -RedirectStandardError (Join-Path $tmp 'join2e.txt') -ArgumentList (($script:PcAsk + @("peer@$two", (OnPcCall $go))) -join ' ')
} {
    $said = Get-Content (Join-Path $tmp 'join2.txt') -Raw -Encoding UTF8; Want ((Ask 'pc-two') -eq 'PC-TWO') "ssh pc-two: $(Ask 'pc-two') / join said: $said"
    $offer = (Invoke-SshLanNative $ssh @('-o', 'BatchMode=yes', '-o', 'PreferredAuthentications=none', '-o', 'StrictHostKeyChecking=accept-new', "peer@$two", 'exit') 15000 -WithError) -join ' '
    Want ($offer -match 'Permission denied \(publickey') "it still offers: $offer"; $b = Back 'PC-TWO'; Want ($b -match $env:COMPUTERNAME) "from PC-TWO: $b"; 'เครื่องใหม่ตั้งตัวเองจนเสร็จ ต่อกันได้สองทาง และปิดรหัสผ่านแล้ว' } { $script:Join.HasExited -and (Quiet) -and (LogText) -match 'PC-TWO|pc-two' -and (LogText) -match '(ปิดล็อกอินด้วยรหัสผ่าน|ยังปิดรหัสผ่าน|ยังเข้า|ไม่อนุญาต|\[!\])' } 240
Step 'เชื่อมเครื่องอื่น' 'BtnStopInvite' 'หยุดเชิญ' { Btn (Find-Connect 'BtnStopInvite') } { Want (-not (Rule 'sshlan-invite').Count) 'the firewall rule is still there'; $dead = $false; try { Invoke-WebRequest $script:Link -UseBasicParsing -TimeoutSec 5 | Out-Null } catch { $dead = $true }; Want $dead 'the link still answers'; 'ลิงก์ตาย กฎไฟร์วอลล์หายไป' } { -not $script:InviteClosing -and (Quiet) }
Step 'เชื่อมเครื่องอื่น' 'InviteTs' 'ติ๊กให้ติดตั้ง Tailscale ด้วย' { (Find-Connect 'InviteTs').IsChecked = $true; Btn (Find-Connect 'BtnInvite') } { $t = (Invoke-WebRequest (Find-Connect 'InviteUrl').Text -UseBasicParsing -TimeoutSec 5).Content; if ($t -is [byte[]]) { $t = [Text.Encoding]::ASCII.GetString($t) }; Want ($t -match 'EXTRA=-Tailscale') 'the joining script does not ask for it'; (Find-Connect 'InviteTs').IsChecked = $false; Stop-Invite; 'ชุดติดตั้งสั่งลง Tailscale (ไม่ได้ลงจริงในการทดสอบ)' }

# --- connect: a USB package ---
Step 'เชื่อมเครื่องอื่น' 'BtnInvitePkg' 'กดแล้วยกเลิก' { Btn (Find-Connect 'BtnInvitePkg') } { Want (-not $script:Busy -and -not (LogText)) 'something was made' }
Step 'เชื่อมเครื่องอื่น' 'BtnInvitePkg' 'สร้างชุดติดตั้ง USB แล้วเปิดที่เครื่องที่สาม' { $script:Usb = Join-Path $env:SSHLAN_TEST_SHARE 'usb'; New-Item -ItemType Directory -Force $script:Usb | Out-Null; [Answer]::Text = $script:Usb; (Find-Connect 'InviteKeyOnly').IsChecked = $false; Btn (Find-Connect 'BtnInvitePkg') } {
    Want (Test-Path (Join-Path $script:Usb 'SSH LAN join\join.cmd')) 'no package'; OnPc 'PC-THREE' "'y' | & 'C:\pc-share\usb\SSH LAN join\join.cmd'" 180000 | Out-File (Join-Path $tmp 'join3.txt')
    Want ((OnPc 'PC-THREE' 'Test-Path "$env:LOCALAPPDATA\Ssh-Lan-Prime-Studio\hello.json"') -eq 'True') "join said: $(Get-Content (Join-Path $tmp 'join3.txt') -Raw)"; 'ชุดติดตั้งทำงานจนจบบนเครื่องที่สาม' } -Max 120
Step 'เชื่อมเครื่องอื่น' 'ConTabPassword' 'ไปหน้าใส่รหัสผ่าน' { Btn (Find-Connect 'ConTabPassword') } { Want (Find-Connect 'BtnPair').IsVisible 'the page did not open' }
Step 'เชื่อมเครื่องอื่น' 'BtnPair' 'จับคู่เครื่องที่ใช้ชุด USB (ไม่ถามรหัส)' { & $untyped; (Find-Connect 'PairBoth').IsChecked = $false; (Find-Connect 'PairBox').Text = "peer@$three"; Btn (Find-Connect 'BtnPair') } { Want ((Ask 'pc-three') -eq 'PC-THREE') "ssh pc-three: $(Ask 'pc-three')"; 'เข้าได้ด้วยกุญแจโดยไม่ถามรหัส' }

# --- connect: swapping keys ---
Step 'เชื่อมเครื่องอื่น' 'ConTabKey,OwnKeyBox' 'หน้าแลกกุญแจ' { Btn (Find-Connect 'ConTabKey') } { Want ((Find-Connect 'OwnKeyBox').Text -match '^ssh-ed25519 ') 'no key' } { (Quiet) -and (Find-Connect 'BtnCopyOwn').IsEnabled }
Step 'เชื่อมเครื่องอื่น' 'BtnCopyOwn' 'คัดลอกกุญแจของเครื่องนี้' { Btn (Find-Connect 'BtnCopyOwn') } { $t = [Windows.Clipboard]::GetText(); Want ($t -match '^ssh-ed25519 ' -and $t -match '# sshlan .*ip=' -and $t -notmatch 'PRIVATE') 'not the public key' }
Step 'เชื่อมเครื่องอื่น' 'BtnSaveOwn' 'บันทึกเป็นไฟล์ .pub' { Btn (Find-Connect 'BtnSaveOwn') } { $t = Get-Content (Join-Path $tmp 'mine.pub') -Raw; Want ($t -match '^ssh-ed25519 ' -and $t -notmatch 'PRIVATE') 'not the public key' } -Text (Join-Path $tmp 'mine.pub')
Step 'เชื่อมเครื่องอื่น' 'BtnPasteClip,PasteBox' 'วางกุญแจส่วนตัว' { [Windows.Clipboard]::SetText(('-----BEGIN OPENSSH {0} KEY-----' -f 'PRIVATE') + "`nabc"); Btn (Find-Connect 'BtnPasteClip') } { Want ((Find-Connect 'ConnectStatus').Text -match 'private' -and -not (Find-Connect 'PasteBox').Text) 'it was taken'; 'ไม่รับ และบอกเหตุผล' }
Step 'เชื่อมเครื่องอื่น' 'BtnPasteClip,PasteBox,TargetBox' 'วางกุญแจของเครื่องที่สาม' {
    $k = OnPc 'PC-THREE' "Get-Content `"`$env:USERPROFILE\.ssh\$($script:SshLanCfg.identityFile).pub`" -TotalCount 1"; $script:Bundle = "$k`n# sshlan user=peer host=PC-THREE ip=$three"; [Windows.Clipboard]::SetText($script:Bundle); Btn (Find-Connect 'BtnPasteClip') } { Want ((Find-Connect 'TargetBox').Text -eq "peer@$three") 'the target was not filled in'; Want ((Find-Connect 'KeyInfo').Text -match 'รหัสตรวจ') 'no check code' }
Step 'เชื่อมเครื่องอื่น' 'BtnBrowse' 'เลือกไฟล์ .pub' { (Find-Connect 'PasteBox').Text = ''; [IO.File]::WriteAllText((Join-Path $tmp 'their.pub'), $script:Bundle); Btn (Find-Connect 'BtnBrowse') } { Want ((Find-Connect 'PasteBox').Text -match '^ssh-ed25519 ') 'the box is empty' } -Text (Join-Path $tmp 'their.pub')
Step 'เชื่อมเครื่องอื่น' 'BtnAdd' 'เพิ่มกุญแจ แล้วเครื่องนั้นเข้ามาจริง' { Btn (Find-Connect 'BtnAdd') } {
    Want ((RuleFrom 'sshd-lan') -match [regex]::Escape($three)) "the firewall lets in: $(RuleFrom 'sshd-lan')"
    $r = Back 'PC-THREE'; Said 'ขากลับ.*ใช้ได้'
    Want ($r -match [regex]::Escape($env:COMPUTERNAME)) "from the third machine: $r"; 'เครื่องที่สามเข้าเครื่องนี้ได้ด้วยกุญแจของเขา' }
Step 'เชื่อมเครื่องอื่น' 'BtnClose' 'ปิดหน้าต่าง' { Btn (Find-Connect 'BtnClose') } { Want (-not $script:ConnectWin) 'still open' }

# --- this PC on the map: opening for a while, protecting, undoing ---
Step 'แผงเครื่อง' '-' 'เลือกเครื่องนี้' { (Find-Map 'RangeBox').Text = (Get-SshLanPrimaryLanIp); Btn (Find-Map 'BtnMapScan') } { Pick (Get-SshLanPrimaryLanIp); Want (-not (Find-Map 'BtnShutdown').IsEnabled) 'it offers to shut this PC down'; 'ปุ่มปิดเครื่องกดไม่ได้กับเครื่องนี้เอง' }
Step 'แผงเครื่อง' 'BtnRdp' 'เครื่องที่เปิด Remote Desktop' { Btn (Find-Map 'BtnRdp') } { $m = @(Started 'mstsc.exe'); EndAll 'mstsc.exe'; Want ($m.Count -and $m[0].CommandLine -match '/v:') 'mstsc did not open'; 'Remote Desktop เปิดไปที่เครื่องนั้น' } { (Quiet) -and ((Get-Date) - $script:StepAt).TotalSeconds -gt 4 }
Step 'แผงเครื่อง' 'BtnShare' 'เครื่องที่แชร์ไฟล์' { Btn (Find-Map 'BtnShare') } { Said 'เปิดไฟล์แชร์ของ' }
Step 'แผงเครื่อง' '-' 'ปุ่ม ตั้งเป็นห้ามแก้' { Btn (Control 'ตั้งเป็นห้ามแก้')[0] } { Want (@(Get-SshLanProtected).Count -eq 1) 'not saved'; Want ((Control 'เลิกห้ามแก้').Count -eq 1) 'the button did not turn' }
Step 'แผงเครื่อง' '-' 'ปุ่ม เลิกห้ามแก้' { Btn (Control 'เลิกห้ามแก้')[0] } { Want (@(Get-SshLanProtected).Count -eq 0) 'still protected' }
Step 'แผงเครื่อง' '-' 'ปุ่ม เปิด (จากนอกบ้าน 1 ชม.)' { Btn (Control 'เปิด')[0] } { Want (@(Get-NetFirewallRule -Name 'sshlan-temp-22-*').Count -eq 1) 'no rule'; Want ((Control 'ปิดตอนนี้').Count -eq 1) 'no close button'; 'กฎชั่วคราวเกิดขึ้น พร้อมเวลาหมดอายุ' }
Step 'แผงเครื่อง' '-' 'ปุ่ม ปิดตอนนี้' { Btn (Control 'ปิดตอนนี้')[0] } { Want (@(Get-NetFirewallRule -Name 'sshlan-temp-*' -ErrorAction SilentlyContinue).Count -eq 0) 'the rule is still there' }
Step 'แผงเครื่อง' '-' 'ปุ่ม เปิด พอร์ตอื่น (พิมพ์ 8899)' { $c = @(Kids (Find-Map 'SideControl') | Where-Object { $_ -is [Windows.Controls.ComboBox] })[0]; $c.SelectedItem = @($c.Items | Where-Object { $_.Tag -eq 'port' })[0]; Btn (Control 'เปิด')[0] } { Want (@(Get-NetFirewallRule -Name 'sshlan-temp-8899-*').Count -eq 1) 'no rule' } -Text '8899'
Step 'แผงเครื่อง' '-' 'ปุ่ม ย้อน' { Btn (Control 'ย้อน')[0] } { Want (@(Get-NetFirewallRule -Name 'sshlan-temp-*' -ErrorAction SilentlyContinue).Count -eq 0) 'the rule is still there' }

# --- the security window ---
Step 'ตรวจความปลอดภัย' 'BtnAudit' 'เปิดหน้าต่าง ตรวจรอบแรกเอง' {
    $script:Hole = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, 23); $script:Hole.Start()
    New-NetFirewallRule -Name 'test-hole' -DisplayName 'test hole' -Protocol TCP -LocalPort 23 -Action Allow -RemoteAddress Any -Profile Any | Out-Null
    Btn (Find-Map 'BtnAudit') } { $r = AuditRow 23; Want ([bool]$r) 'port 23 is not in the list'; Want ($r.Color -eq 'red' -and $r.SwitchEnabled) "it is $($r.Color), the button: $($r.SwitchLabel)"; "$(@((Find-Audit 'FindingGrid').ItemsSource).Count) แถว พบพอร์ตที่เปิดทิ้งไว้" } { $script:AuditWin -and (Find-Audit 'FindingGrid').ItemsSource -and (Quiet) } 180
Step 'ตรวจความปลอดภัย' '-' 'ปุ่มปิดพอร์ตในแถว ตอบ ไม่' { PressRow (AuditRow 23) } { Want ((Rule 'test-hole').Count -eq 1) 'it was closed anyway' } -Yes $false
Step 'ตรวจความปลอดภัย' '-' 'ปุ่มปิดพอร์ตในแถว' { PressRow (AuditRow 23) } { Want ((Rule 'test-hole').Count -eq 0) 'the rule still lets everyone in'; 'กฎที่เปิดให้ทุกคนถูกปิด' } -Max 180
Step 'ตรวจความปลอดภัย' '-' 'ปุ่ม ดูรายการย้อน' { PressRow (AuditRow 23) } { Want ((Find-Map 'SideActs').IsVisible -and (Control 'ย้อน').Count -ge 1) 'the list of changes is not showing'; 'พาไปหน้าของเครื่องนั้น' }
Step 'แผงเครื่อง' '-' 'ปุ่ม ย้อน (คืนพอร์ตที่ปิด)' { Btn (Control 'ย้อน')[0] } { Want ((Rule 'test-hole').Count -eq 1) 'the rule did not come back' }
Step 'ตรวจความปลอดภัย' 'BtnAuditRun' 'ตรวจอีกครั้ง' {
    # two of them this time: "close all" asks about a list
    $script:Hole2 = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, 21); $script:Hole2.Start(); New-NetFirewallRule -Name 'test-hole2' -DisplayName 'test hole 2' -Protocol TCP -LocalPort 21 -Action Allow -RemoteAddress Any -Profile Any | Out-Null
    Btn (Find-Audit 'BtnAuditRun') } { Want ((AuditRow 23).Color -eq 'red' -and (AuditRow 21).Color -eq 'red') 'the ports are not red' } -Max 180
Step 'ตรวจความปลอดภัย' 'BtnAuditFixAll' 'ปิดทุกพอร์ตที่เสี่ยง' { $script:FixAll = "$((Find-Audit 'BtnAuditFixAll').Content)"; Btn (Find-Audit 'BtnAuditFixAll') } { Want ((Rule 'test-hole').Count -eq 0 -and (Rule 'test-hole2').Count -eq 0) 'still open'; Want ($script:FixAll -match '\((\d+)\)' -and [int]$Matches[1] -ge 2) "it said: $($script:FixAll)"; $script:FixAll } -Max 300
Step 'ตรวจความปลอดภัย' 'BtnAuditFolder' 'เปิดโฟลเดอร์ผล' { Btn (Find-Audit 'BtnAuditFolder') } { $e = @(Started 'explorer.exe'); EndAll 'explorer.exe'; Want ($e.Count -gt 0) 'no window'; Want (@(Get-ChildItem $env:SSH_LAN_DATA_DIR -Filter 'audit-*.json' -Recurse).Count -gt 0) 'no result file' } { (Quiet) -and ((Get-Date) - $script:StepAt).TotalSeconds -gt 3 }
Step 'ตรวจความปลอดภัย' 'BtnAuditProbe' 'ทดสอบจากข้างนอก (Tailscale จำลอง)' { Btn (Find-Audit 'BtnAuditProbe') } { $t = @(Get-Content $env:SSHLAN_TEST_TS); Want ($t[0] -match 'exit-node=test-phone' -and $t[-1] -match 'exit-node=$') "asked Tailscale: $($t -join ' ; ')"; 'สลับทางออกแล้วคืนค่าเดิม (ยังไม่ได้ลองกับมือถือจริง)' } -Max 240
# a router that has a port open (played by a small program on this PC) and a firewall that is off
Step 'ตรวจความปลอดภัย' 'BtnAuditRun' 'ตรวจตอนไฟร์วอลล์ปิด และเราเตอร์เปิดพอร์ตไว้' {
    $script:Fw0 = @{}; foreach ($p in 'Domain', 'Private', 'Public') { $script:Fw0[$p] = "$((Get-NetFirewallProfile -Name $p).Enabled)" }
    $script:IgdLog = Join-Path $tmp 'router.log'; $me = Get-SshLanPrimaryLanIp
    $script:Igd = Start-Process python -ArgumentList "`"$(Join-Path $PSScriptRoot 'fake-router.py')`" $me `"$script:IgdLog`"" -PassThru -WindowStyle Hidden
    Set-NetFirewallProfile -Profile 'Domain', 'Private', 'Public' -Enabled False
    for ($i = 0; $i -lt 40 -and -not (Test-Path $script:IgdLog); $i++) { Start-Sleep -Milliseconds 250 }
    Btn (Find-Audit 'BtnAuditRun') } { Want ([bool](SwitchRow 'เปิดไฟร์วอลล์')) 'no row for the firewall'; Want ([bool](SwitchRow 'ลบการเปิดพอร์ตที่เราเตอร์')) "no row for the router's port; it heard: $((Get-Content $script:IgdLog) -join ' ; '); internet: $((Find-Audit 'InternetLine').Text)" } -Max 180
Step 'ตรวจความปลอดภัย' '-' 'ปุ่ม ลบการเปิดพอร์ตที่เราเตอร์' { PressRow (SwitchRow 'ลบการเปิดพอร์ตที่เราเตอร์') } { $t = (Get-Content $script:IgdLog) -join ' ; '; Want ($t -match 'DeletePortMapping 9443 TCP') "the router heard: $t; the app: $(LogText)"; 'เราเตอร์ได้คำสั่งลบพอร์ตนั้น พอร์ตอื่นไม่ถูกแตะ (เราเตอร์จำลอง)' } -Max 180
Step 'แผงเครื่อง' '-' 'ปุ่ม ย้อน (คืนพอร์ตที่เราเตอร์)' { Pick (Get-SshLanPrimaryLanIp); $window.UpdateLayout(); $script:UndoText = 'ที่เราเตอร์' } { $t = (Get-Content $script:IgdLog) -join ' ; '; Want ($t -match 'AddPortMapping 9443 TCP') "the router heard: $t; the app: $(LogText)" } { UndoWhenThere }
Step 'ตรวจความปลอดภัย' '-' 'ปุ่ม เปิดไฟร์วอลล์' { PressRow (SwitchRow 'เปิดไฟร์วอลล์') } { Want (-not @(Get-NetFirewallProfile | Where-Object { "$($_.Enabled)" -ne 'True' }).Count) "still off: $(LogText)"; Want ((Rule 'sshd-lan').Count -eq 1 -and -not (Rule 'sshlan-keep-22').Count) 'the range chosen for SSH was widened'; 'ไฟร์วอลล์เปิดครบ และวงที่เลือกไว้ให้ SSH ไม่ถูกขยาย' } -Max 180
Step 'แผงเครื่อง' '-' 'ปุ่ม ย้อน (คืนไฟร์วอลล์)' { Pick (Get-SshLanPrimaryLanIp); $window.UpdateLayout(); $script:UndoText = 'เปิดไฟร์วอลล์' } { $on = @(Get-NetFirewallProfile | Where-Object { "$($_.Enabled)" -eq 'True' }).Count; foreach ($p in $script:Fw0.Keys) { Set-NetFirewallProfile -Name $p -Enabled $script:Fw0[$p] }; try { $script:Igd.Kill() } catch { }; Want ($on -eq 0) "$on kinds of network still have it on: $(LogText)" } { UndoWhenThere }
Step 'ตรวจความปลอดภัย' '-' 'ปิดหน้าต่าง' { $script:Hole.Stop(); $script:Hole2.Stop(); Remove-NetFirewallRule -Name 'test-hole', 'test-hole2' -ErrorAction SilentlyContinue; $script:AuditWin.Close() } { Want (-not $script:AuditWin -and -not (Find 'BusyBar').IsVisible) 'still open, or the bar still runs' }

# --- restart and shut down another machine ---
Step 'แผนผัง' 'BtnMapScan' 'สแกนอีกสามเครื่องอีกครั้ง' { (Find-Map 'RangeBox').Text = '10.77.0.11-13'; Btn (Find-Map 'BtnMapScan') } { Want (@($script:MapDevices | Where-Object { $_.Alias }).Count -eq 3) 'the paired machines are not recognised'; 'จำเครื่องที่จับคู่แล้วได้ครบ 3' }
Step 'แผงเครื่อง' 'BtnShutdown' 'กดแล้วตอบ ไม่' { Pick $two; Btn (Find-Map 'BtnShutdown') } { Want (-not (LogText) -and (docker inspect -f '{{.State.Running}}' PC-TWO) -eq 'true') 'it was sent anyway'; 'ถามยืนยันก่อน' } -Yes $false
Step 'แผงเครื่อง' 'BtnShutdown' 'ปิดเครื่องอื่น' { Pick $two; Btn (Find-Map 'BtnShutdown') } { Want ((docker inspect -f '{{.State.Running}}' PC-TWO) -eq 'false') "it still runs: $(LogText)"; 'เครื่องนั้นดับจริง' } { (Quiet) -and (((docker inspect -f '{{.State.Running}}' PC-TWO) -eq 'false') -or ((Get-Date) - $script:StepAt).TotalSeconds -gt 40) }
Step 'แผงเครื่อง' 'BtnRestart' 'รีสตาร์ทเครื่องอื่น' { Pick $three; Btn (Find-Map 'BtnRestart') } { Want ((docker inspect -f '{{.State.Running}}' PC-THREE) -eq 'false') "it still runs: $(LogText)"; 'เครื่องนั้นลงไปแล้ว (คอนเทนเนอร์ไม่กลับขึ้นเอง)' } { (Quiet) -and (((docker inspect -f '{{.State.Running}}' PC-THREE) -eq 'false') -or ((Get-Date) - $script:StepAt).TotalSeconds -gt 40) }
Step 'แผงเครื่อง' 'BtnSideSsh' 'เครื่องที่ปิดอยู่' { Show-MainTab 'map'; Btn (Find-Map 'BtnSideSsh') } { Want (-not @(Started 'ssh.exe' | Where-Object { $_.CommandLine -match "'?pc-three'?$" }).Count) 'a window was opened'; Said '\[!\]'; 'บอกว่าไม่ตอบ ไม่เปิดหน้าต่างค้าง' }
Step 'แผงเครื่อง' 'BtnSideClose' 'ปิดแผง' { Btn (Find-Map 'BtnSideClose') } { Want (-not (Find-Map 'MapSide').IsVisible) 'still open' }

# --- this PC's address ---
Step 'หน้าหลัก' 'StaticIpBox' 'พิมพ์เลข IP ผิด' { (Find 'StaticIpBox').Text = '300.1'; Btn (Find 'BtnStaticIp') } { Said 'เลข IP ไม่ถูกต้อง' }
Step 'หน้าหลัก' 'BtnStaticIp,StaticIpBox,ExtraIpBox' 'ตั้ง IP คงที่ (เลขเดิม) และเก็บอีกเลข' { $script:Ip0 = Get-SshLanPrimaryLanIp; $p = $script:Ip0 -split '\.'; $script:Spare = "$($p[0..2] -join '.').$(if ([int]$p[3] -gt 200) { 199 } else { [int]$p[3] + 41 })"; (Find 'StaticIpBox').Text = $script:Ip0; (Find 'ExtraIpBox').Text = $script:Spare; Btn (Find 'BtnStaticIp') } {
    Want ((Get-SshLanPrimaryLanIp) -eq $script:Ip0) 'the address changed'; Want ((Get-SshLanIpMode $script:Ip0) -eq 'static') 'it is not fixed'; Want (@(Get-SshLanExtraIps) -contains $script:Spare) 'no second address'; Want ((Find 'IpModeLine').Text -match 'คงที่') 'the header does not say so' } { (Quiet) -and -not $script:ChromeJob } 120
Step 'หน้าหลัก' 'BtnRemoveExtra' 'เอา IP ชั่วคราวออก' { Btn (Find 'BtnRemoveExtra') } { Want (@(Get-SshLanExtraIps).Count -eq 0) 'still there'; Want (-not (Find 'BtnRemoveExtra').IsVisible) 'the button is still there' } { (Quiet) -and -not $script:ChromeJob }
Step 'หน้าหลัก' 'BtnDhcp' 'คืนเป็น IP อัตโนมัติ' { Btn (Find 'BtnDhcp') } { $n = Get-SshLanPrimaryLanIp; Want ([bool]$n -and (Get-SshLanIpMode $n) -eq 'dhcp') "address $n, $(if ($n) { Get-SshLanIpMode $n })" } { (Quiet) -and -not $script:ChromeJob } 120

# --- turning SSH off, the window's own buttons ---
Step 'หน้าหลัก' 'BtnRemove' 'กดแล้วตอบ ไม่' { Btn (Find 'BtnRemove') } { Want ((Get-Service sshd).Status -eq 'Running') 'it was stopped anyway' } -Yes $false
Step 'หน้าหลัก' 'BtnRemove' 'ปิดการรับ SSH' { Btn (Find 'BtnRemove') } { Want ((Get-Service sshd).Status -eq 'Stopped') 'still running'; Want (-not (Rule 'sshd-lan').Count) 'the rule is still there' }
Step 'หน้าหลัก' 'BtnTest' 'ทดสอบตอนปิดอยู่' { Btn (Find 'BtnTest') } { Said 'เครื่องนี้ปิดรับ SSH อยู่ กด "เปิดรับ SSH"'; 'บอกว่าหยุดอยู่ และให้กดปุ่มไหน' } -Max 180
Step 'หน้าหลัก' 'Maximize' 'ขยายเต็มจอ' { $script:W0 = $window.ActualWidth; Btn (Find 'Maximize') } { Want ("$($window.WindowState)" -eq 'Maximized') 'not full screen' } { ((Get-Date) - $script:StepAt).TotalSeconds -gt 1 }
Step 'หน้าหลัก' 'Maximize' 'คืนขนาดเดิม' { Btn (Find 'Maximize') } { Want ([Math]::Abs($window.ActualWidth - $script:W0) -lt 2) 'another size' } { ((Get-Date) - $script:StepAt).TotalSeconds -gt 1 }
Step 'หน้าหลัก' 'Minimize' 'ย่อหน้าต่าง' { Btn (Find 'Minimize') } { $s = "$($window.WindowState)"; $window.WindowState = 'Normal'; Want ($s -eq 'Minimized') $s } { ((Get-Date) - $script:StepAt).TotalSeconds -gt 1 }
# last: this one closes the window it is pressed in
Step 'หน้าหลัก' 'BtnUpdate,CloseWindow' 'มีเวอร์ชันใหม่ในโฟลเดอร์' { [IO.File]::WriteAllText((Join-Path $AppRoot 'VERSION'), "9.9.9`n") } { Want ((Find 'BtnUpdate').Content -match '9\.9\.9') 'it does not name the version'; Btn (Find 'BtnUpdate'); $script:Closing = Get-Date; 'ปุ่มขึ้นเองและบอกเลขเวอร์ชัน' } { (Find 'BtnUpdate').IsVisible } 30

$script:Cur = $null; $script:Phase = ''
$script:Drive = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input); $script:Drive.Interval = [TimeSpan]::FromMilliseconds(120)
$script:Drive.Add_Tick({
    [Guard]::Tick()
    if (-not $window -or -not $window.IsLoaded) { return }
    $c = $script:Cur
    if (-not $c) {
        if (-not $steps.Count) { $script:Drive.Stop(); return }
        $script:Cur = $c = $steps.Dequeue(); $script:StepAt = Get-Date; $script:Phase = 'do'; $script:Error1 = ''
        (Find 'LogList').Children.Clear(); (Find 'Toast').Visibility = 'Collapsed'; [Answer]::Yes = $c.Yes; [Answer]::Text = $c.Text; [void][Answer]::TakeSeen()
        # not from inside this tick: a dialog the press opens must not stop the clock
        [void]$window.Dispatcher.BeginInvoke([Action]{ try { & $script:Cur.Do } catch { $script:Error1 = $_.Exception.Message }; $script:Phase = 'wait'; $script:DoneSince = $null })
        return
    }
    if ($script:Phase -ne 'wait') { if (((Get-Date) - $script:StepAt).TotalSeconds -gt $c.Max) { Note $c.Screen $c.Button $c.Did 'FAILED' "never came back: $([Answer]::TakeSeen() -join ' | ')"; $script:Cur = $null }; return }
    $late = ((Get-Date) - $script:StepAt).TotalSeconds -gt $c.Max
    $over = $false; if (-not $script:Error1) { try { $over = -not [Answer]::Open() -and [bool](& $c.Until) } catch { $script:Error1 = "waiting: $($_.Exception.Message)" } }
    if (-not $over -and -not $late -and -not $script:Error1) { $script:DoneSince = $null; return }
    if ($over) { if (-not $script:DoneSince) { $script:DoneSince = Get-Date; $script:DoneTicks = 0 }; $script:DoneTicks++; if ($script:DoneTicks -lt 5 -or ((Get-Date) - $script:DoneSince).TotalMilliseconds -lt 500) { return } }   # looked at five times: a dialog that is slow to open is not "nothing happened"
    $why = $script:Error1; $detail = ''
    if (-not $why -and $late) { $why = "not over after $($c.Max) s: $((LogText) -split "`n" | Select-Object -Last 3)" }
    if (-not $why) { try { $detail = "$(@(& $c.Check) -join ' ')".Trim() } catch { $why = $_.Exception.Message } }
    $asked = @([Answer]::TakeSeen())
    if ($why) { & $script:Shot $window ('failed-' + $script:Rows.Count) }
    Note $c.Screen $c.Button $c.Did $(if ($why) { 'FAILED' } else { 'ok' }) ($(if ($why) { "$why | log: $((LogText) -replace "`n", ' / ')" } else { $detail }) + $(if ($why -and $asked) { " | asked: $($asked -join ' || ')" }))
    $script:Cur = $null
})
# an error that got past everything in the app is a failure of its own, whatever step it came up in. It also stops the timer it came up in
[Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({
    param($s, $e)
    $e.Handled = $true; $x = $e.Exception; while ($x.InnerException) { $x = $x.InnerException }
    Note $(if ($script:Cur) { $script:Cur.Screen } else { '-' }) $(if ($script:Cur) { $script:Cur.Button } else { '-' }) 'an error nobody expected' 'FAILED' "$($x.GetType().Name): $($x.Message) $(if ($x.ErrorRecord) { $x.ErrorRecord.ScriptStackTrace -replace "`r?`n", ' < ' })"
    if ($script:Drive.IsEnabled) { $script:Drive.Stop(); $script:Drive.Start() }
})
[Answer]::Start()
[Guard]::Start([Windows.Threading.Dispatcher]::CurrentDispatcher, [runspace]::DefaultRunspace)
$script:Drive.Start()
# every named control of the windows, read from their files: one that no step touched is reported
$script:Controls = @(foreach ($f in 'ssh-lan-ui.xaml', 'ssh-lan-topology.xaml', 'ssh-lan-connect.xaml', 'ssh-lan-audit.xaml') {
    $t = [IO.File]::ReadAllText((Join-Path $AppRoot "scripts\$f")); foreach ($m in [regex]::Matches($t, '<(Button|TextBox|ComboBox|CheckBox|Slider)\b[^>]*?\sx?:?Name="(\w+)"')) { $m.Groups[2].Value } }) | Select-Object -Unique
. (Join-Path $AppRoot 'scripts\app.ps1')

# the window has closed: did the update button bring the new one up?
Start-Sleep -Seconds 6
$again = @(Get-CimInstance Win32_Process | Where-Object { $_.CreationDate -ge $script:Closing -and ($_.Name -eq 'SSH LAN.exe' -or $_.CommandLine -match 'app\.ps1') -and $_.ProcessId -ne $PID })
Note 'หน้าหลัก' 'BtnUpdate,CloseWindow' 'เปิดใหม่เป็นเวอร์ชันล่าสุด' $(if ($again.Count) { 'ok' } else { 'FAILED' }) $(if ($again.Count) { 'หน้าต่างเดิมปิด แอปใหม่เปิดขึ้นมา' } else { 'no new app' })
$again | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force } catch { } }
$script:Known['BtnAdmin'] = $true; Note 'หน้าหลัก' 'BtnAdmin' 'เปิดใหม่แบบผู้ดูแล' 'other' 'ตรวจแยกใน admin-button.ps1 เพราะตัวทดสอบนี้เป็นผู้ดูแลอยู่แล้ว ปุ่มจึงไม่ขึ้น'
foreach ($n in $script:Controls) { if (-not $script:Known.ContainsKey($n) -and $n -notin 'InviteUrl', 'InviteSh', 'InviteCode', 'ToggleButton') { Note '-' $n 'no step presses this' 'FAILED' } }
$bad = @($script:Rows | Where-Object Result -eq 'FAILED'); $left = $steps.Count
$md = @("| หน้าจอ | ปุ่ม | ที่ลอง | ผล | รายละเอียด |", '|---|---|---|---|---|') + @($script:Rows | ForEach-Object { "| $($_.Screen) | $($_.Button) | $($_.Did) | $($_.Result) | $("$($_.Detail)" -replace '\|', '/') |" })
if ($env:GITHUB_STEP_SUMMARY) { $md | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append -Encoding utf8 }
$md | Out-File -FilePath (Join-Path $tmp 'buttons.md') -Encoding utf8
foreach ($f in 'join2.txt', 'join2e.txt', 'join3.txt') { $p = Join-Path $tmp $f; if (Test-Path $p) { Write-Host "--- $f"; Get-Content $p -Encoding UTF8 | Select-Object -Last 30 } }
Write-Host "$(@($script:Rows | Where-Object Result -eq 'ok').Count) ok, $($bad.Count) failed, $left never reached"
exit $(if ($bad.Count -or $left) { 1 } else { 0 })
