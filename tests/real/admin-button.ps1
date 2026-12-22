# The one button buttons.ps1 cannot press, because the build machine is an administrator already: "เปิดใหม่แบบผู้ดูแล". The app is started
# here with an ordinary person's rights, the button is pressed, and the app must come back as an administrator while the first window
# closes. (On a PC at home Windows asks first; the build machine is set to answer that question itself.)
param([Parameter(Mandatory)][string]$AppRoot, [string]$Out = (Join-Path $env:RUNNER_TEMP 'admin-button.txt'), [switch]$Inner)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
if ($env:GITHUB_ACTIONS -ne 'true' -and -not $Inner) { throw 'only for a throw-away build machine' }
if ($Inner) {
    function Say([string]$Line) { Add-Content -LiteralPath $Out -Value $Line -Encoding UTF8 }
    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, UIAutomationProvider
        $script:Began = Get-Date
        $drive = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input); $drive.Interval = [TimeSpan]::FromMilliseconds(250)
        $drive.Add_Tick({
            if (-not $window -or -not $window.IsLoaded) { return }
            $b = $window.FindName('BtnAdmin')
            if ($b.IsVisible) {
                $drive.Stop(); Say "rights admin=$(Test-SshLanUiAdmin)"; Say 'the button is there'
                (New-Object Windows.Automation.Peers.ButtonAutomationPeer $b).GetPattern('Invoke').Invoke()
            } elseif (((Get-Date) - $script:Began).TotalSeconds -gt 60) { $drive.Stop(); Say 'the button never came'; $window.Close() }
        })
        $drive.Start()
        . (Join-Path $AppRoot 'scripts\app.ps1')
        Say 'the first window closed'
    } catch { Say "error: $($_.Exception.Message)" }
    exit
}
Add-Type -Namespace Real -Name Token -MemberDefinition @'
[DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr token);
[DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int what, out int value, int size, out int got);
public static bool Elevated(IntPtr process) { IntPtr t; int v, n; return OpenProcessToken(process, 8, out t) && GetTokenInformation(t, 20, out v, 4, out n) && v != 0; }
'@
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
Remove-Item $Out -ErrorAction SilentlyContinue
Set-Content (Join-Path $env:RUNNER_TEMP 'as-person.cmd') -Encoding ascii -Value "@`"$ps`" -NoProfile -STA -ExecutionPolicy Bypass -File `"$PSCommandPath`" -AppRoot `"$AppRoot`" -Out `"$Out`" -Inner"
runas /trustlevel:0x20000 "cmd /c `"$(Join-Path $env:RUNNER_TEMP 'as-person.cmd')`""
$again = $null
for ($i = 0; $i -lt 90 -and -not $again; $i++) {
    Start-Sleep -Seconds 1
    $again = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'app\.ps1' -and $_.CommandLine -notmatch 'admin-button' })[0]
    if ((Test-Path $Out) -and (Get-Content $Out -Raw) -match 'never came|error:|first window closed' -and $i -gt 5 -and -not $again) { Start-Sleep -Seconds 5; $again = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'app\.ps1' -and $_.CommandLine -notmatch 'admin-button' })[0]; break }
}
$up = $false
if ($again) { $p = Get-Process -Id $again.ProcessId; for ($i = 0; $i -lt 30 -and "$($p.MainWindowTitle)" -notmatch 'SSH LAN'; $i++) { Start-Sleep -Seconds 1; $p.Refresh() }; $up = [Real.Token]::Elevated($p.Handle); "came back: window '$($p.MainWindowTitle)', administrator $up"; $title = $p.MainWindowTitle; Stop-Process -Id $p.Id -Force }
Start-Sleep -Seconds 1
$said = @(if (Test-Path $Out) { Get-Content $Out -Encoding UTF8 }); $said
$ok = $up -and $title -match 'SSH LAN' -and ($said -match 'admin=False') -and ($said -match 'first window closed')
"$(if ($ok) { 'ok' } else { 'FAILED' }) | หน้าหลัก | BtnAdmin | เปิดใหม่แบบผู้ดูแล | $(if ($ok) { 'เปิดกลับมาเป็นผู้ดูแล และหน้าต่างเดิมปิด' } else { $said -join ' / ' })"
if (-not $ok) { exit 1 }
