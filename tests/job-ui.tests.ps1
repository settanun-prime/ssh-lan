# --- background jobs: what is typed in the window reaches the work, lines arrive while it runs, questions wait for an answer ---
. "$PSScriptRoot\assert.ps1"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$env:SSH_LAN_UI = '1'
$env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-jobs-' + [guid]::NewGuid().ToString('N'))
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')
$root = $TestRoot
$window = New-Object Windows.Window
$script:Lines = New-Object 'System.Collections.Generic.List[string]'
$script:Asked = @()
function Add-Log([string]$Line) { $script:Lines.Add($Line) }
function Show-AppMessage([string]$Text, [string]$Buttons, [string]$Icon) { $script:Asked += $Text; 'Yes' }
. (Join-Path $TestRoot 'scripts\job-ui.ps1')
function Wait-Ui([scriptblock]$Until, [int]$Ms = 60000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Until) -and $sw.ElapsedMilliseconds -lt $Ms) {
        $f = New-Object Windows.Threading.DispatcherFrame
        [void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Background, [Action]{ $f.Continue = $false })
        [Windows.Threading.Dispatcher]::PushFrame($f); Start-Sleep -Milliseconds 5
    }
    Assert-True ([bool](& $Until)) "finished within $Ms ms"
}
try {
    # every name ssh-lan.ps1 has as a parameter of its own: loading it must not empty the value (this is how the range box was ignored)
    $names = 'Action', 'LoginUser', 'Subnet', 'Target', 'AsUser', 'Alias', 'Range', 'Mac', 'Command'
    $with = @{}; foreach ($n in $names) { $with[$n] = "v-$n" }
    $script:J = $null
    [void](Start-UiWork { "$Action|$LoginUser|$Subnet|$Target|$AsUser|$Alias|$Range|$Mac|$Command" } $with { param($j) $script:J = $j })
    Wait-Ui { $script:J }
    Assert-Equal $script:J.Error '' 'no error'
    Assert-Equal $script:J.Result[0] (($names | ForEach-Object { "v-$_" }) -join '|') 'every value arrives under its own name'

    # a second job in the same worker starts clean and fast
    $script:J = $null; $sw = [Diagnostics.Stopwatch]::StartNew()
    [void](Start-UiWork { "[$Subnet]"; $Out.Extra = 7 } @{} { param($j) $script:J = $j })
    Wait-Ui { $script:J }
    Assert-Equal $script:J.Result[0] '[]' 'nothing left over from the job before'
    Assert-Equal $script:J.Out.Extra 7 '$Out comes back'
    Assert-True ($sw.ElapsedMilliseconds -lt 1000) "a warm worker answers quickly ($($sw.ElapsedMilliseconds) ms)"

    # lines arrive while the job is still running, in order; the window thread is free meanwhile
    $script:J = $null; $script:Lines.Clear()
    [void](Start-UiWork { Write-Host 'one'; Start-Sleep -Milliseconds 700; Add-Log 'two'; Write-Host ''; throw 'broken' } @{} { param($j) $script:J = $j } -Log)
    Wait-Ui { $script:Lines.Count }
    Assert-True (-not $script:J) 'the first line is here before the job is over'
    Wait-Ui { $script:J }
    Assert-Equal ($script:Lines -join ',') 'one,two,[!] broken' 'every line, in order, then the reason it failed'

    # a question from the middle of a job
    $script:J = $null
    [void](Start-UiWork { if (Show-SshLanQuestion 'let BOX in?') { 'yes' } else { 'no' } } @{} { param($j) $script:J = $j })
    Wait-Ui { $script:J }
    Assert-Equal $script:J.Result[0] 'yes' 'the answer reaches the job'
    Assert-Equal ($script:Asked -join '') 'let BOX in?' 'asked once, in the window'

    # pieces sent on the way
    $script:J = $null; $script:Got = @()
    [void](Start-UiWork { 1..3 | ForEach-Object { Send-Ui 'rows' $_ } } @{} { param($j) $script:J = $j } { param($k, $d) $script:Got += "$k$d" })
    Wait-Ui { $script:J }
    Assert-Equal ($script:Got -join ',') 'rows1,rows2,rows3' 'pieces arrive before the end'
    Assert-True (-not $script:UiPump.IsEnabled) 'nothing ticks when nothing runs'

    # work goes back to the worker that has done it before, new work to the one that knows least
    Initialize-UiWorkers 3; Wait-Ui { -not $script:UiJobs.Count -and -not $script:UiDone.Count }
    $who = { "picture:" + [runspace]::DefaultRunspace.InstanceId }
    $script:J = $null; [void](Start-UiWork $who @{} { param($j) $script:J = $j }); Wait-Ui { $script:J }; $first = $script:J.Result[0]
    $script:J = $null; [void](Start-UiWork { [runspace]::DefaultRunspace.InstanceId } @{} { param($j) $script:J = $j }); Wait-Ui { $script:J }
    Assert-True ("picture:$($script:J.Result[0])" -ne $first) 'new work leaves the worker that knows the picture alone'
    $script:J = $null; [void](Start-UiWork $who @{} { param($j) $script:J = $j }); Wait-Ui { $script:J }
    Assert-Equal $script:J.Result[0] $first 'the same work goes to the same worker'
    Initialize-UiWorkers 5; Wait-Ui { -not $script:UiJobs.Count -and -not $script:UiDone.Count }
    Assert-True ($script:UiIdle.Count -le 4) 'four workers are kept, not more'
    Assert-Equal @($script:UiKnows.Keys | Where-Object { $_ -notin @($script:UiIdle.ToArray() | ForEach-Object { $_.InstanceId }) }).Count 0 'nothing is remembered about a worker that is gone'

    # an error in a timer's tick: Windows leaves that timer dead, the app brings it back
    $script:Ticks = 0; $script:Broke = 0
    $window.Dispatcher.Add_UnhandledException({ param($s, $e) $e.Handled = $true; $script:Broke++; Restart-UiTimers })
    $script:TestTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input); $script:TestTimer.Interval = [TimeSpan]::FromMilliseconds(15)
    $script:TestTimer.Add_Tick({ $script:Ticks++; if ($script:Ticks -eq 1) { throw 'broken tick' } })
    $script:TestTimer.Start(); Wait-Ui { $script:Ticks -ge 3 } 10000; $script:TestTimer.Stop()
    Assert-Equal $script:Broke 1 'the error was seen once'
} finally { Remove-Item -LiteralPath $env:SSH_LAN_DATA_DIR -Recurse -Force -ErrorAction SilentlyContinue }
