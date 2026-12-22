# background work for the windows, dot-sourced by app.ps1. The window's own thread only draws and answers clicks:
# anything that asks Windows, the network or another program runs in a worker, and its result comes back here.
# A worker is a runspace that keeps the app's functions loaded, so the next job starts at once.
$script:UiJobs = New-Object 'System.Collections.Generic.List[object]'
$script:UiIdle = New-Object 'System.Collections.Generic.Stack[object]'
$script:UiDone = New-Object 'System.Collections.Generic.Queue[object]'
$script:UiAsks = New-Object 'System.Collections.Generic.Queue[object]'
$script:UiPump = $null
# made once: PowerShell compiles a script block every time it is turned into a delegate, about a millisecond on the window's thread
$script:UiCompleteAction = [Action]{ Complete-UiJob }
$script:UiWarming = New-Object 'System.Collections.Generic.Queue[object]'   # workers still loading, that nobody has asked for yet

# runs in the worker. The work arrives as text: a script block keeps belonging to the thread that made it.
# The values in With are set after the app's files are loaded, because ssh-lan.ps1 has parameters of its own (Range, Target,
# Alias, Mac...) and loading it empties a variable of the same name
$script:UiWorker = @'
param($Job, $Root)
$ErrorActionPreference = 'Stop'
if (-not $global:SshLanUiWorker) {
    # the window comes first: a worker only takes the processor time the window leaves
    try { [Threading.Thread]::CurrentThread.Priority = 'BelowNormal' } catch { }
    $env:SSH_LAN_UI = '1'
    . (Join-Path $Root 'scripts\ssh-lan-common.ps1')
    . (Join-Path $Root 'scripts\ssh-lan\ssh-lan.ps1')
    function Add-Log([string]$Line) { $global:UiJob.Q.Enqueue(@{ K = 'log'; D = $Line }) }
    # hand something to the job's -On block while the work goes on
    function Send-Ui([string]$Kind, $Data) { $global:UiJob.Q.Enqueue(@{ K = $Kind; D = $Data }) }
    # a yes/no question from the middle of a job: the window asks it, on top of itself, and this thread waits for the answer
    function Show-SshLanQuestion([string]$Text, [string]$Icon = 'Question') {
        $ask = @{ Text = $Text; Icon = $Icon; Yes = $false; Answered = New-Object Threading.ManualResetEvent $false }
        $global:UiJob.Q.Enqueue(@{ K = 'ask'; D = $ask })
        [void]$ask.Answered.WaitOne()
        return [bool]$ask.Yes
    }
    $global:SshLanUiWorker = $true
}
if (-not $Job) { return }
$global:UiJob = $Job
& {
    $Out = $Job.Out
    foreach ($k in @($Job.With.Keys)) { Set-Variable -Name $k -Value $Job.With[$k] }
    $work = [scriptblock]::Create($Job.Text)
    if ($Job.Log) { & $work *>&1 | ForEach-Object { $line = "$_".TrimEnd(); if ($line.Trim()) { Add-Log $line } } }
    else { & $work }
}
'@

# load the app's functions into $Count workers ahead of the first click
function Initialize-UiWorkers([int]$Count = 1) { for ($i = 0; $i -lt $Count; $i++) { $script:UiWarming.Enqueue((Start-UiWork $null)) } }

# $Work runs in a worker with the variables in $With; $Then gets the finished job on the window's thread:
# .Result = what the work returned, .Out = what it put in $Out, .Error = why it failed ('' when it did not), .With
# -Log: every line the work writes goes to the log instead of .Result
function Start-UiWork([scriptblock]$Work, [hashtable]$With = @{}, [scriptblock]$Then = $null, [scriptblock]$On = $null, [switch]$Log) {
    $job = @{
        Text = "$Work"; With = $With; Then = $Then; On = $On; Log = [bool]$Log; Out = [hashtable]::Synchronized(@{})
        Q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'; Result = @(); Error = ''; Rs = $null; Ps = $null; Handle = $null; Next = $null; Started = [datetime]::Now
    }
    # a worker that is still loading takes the job as the next thing it does: sooner than a new one could
    if ($Work -and -not $script:UiIdle.Count -and $script:UiWarming.Count) {
        $w = $script:UiWarming.Dequeue()
        if (-not $w.Handle -or -not $w.Handle.IsCompleted) { $w.Next = $job; return $job }
    }
    $rs = $null
    while ($script:UiIdle.Count) { $rs = $script:UiIdle.Pop(); if ("$($rs.RunspaceStateInfo.State)" -eq 'Opened') { break }; $rs = $null }
    if (-not $rs) {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'; $rs.ThreadOptions = 'ReuseThread'
        # opening one takes 30-150 ms: it happens in the background and the job starts when it is ready (Step-UiJobs)
        $rs.OpenAsync()
    }
    Invoke-UiJob $job $rs
    return $job
}

function Invoke-UiJob($job, $rs) {
    $job.Rs = $rs
    $script:UiJobs.Add($job)
    if ("$($rs.RunspaceStateInfo.State)" -eq 'Opened') { Start-UiJobNow $job }
    if (-not $script:UiPump) {
        $script:UiPump = New-Object System.Windows.Threading.DispatcherTimer
        $script:UiPump.Interval = [TimeSpan]::FromMilliseconds(15)
        $script:UiPump.Add_Tick({ Step-UiJobs })
    }
    # ticks only while something is running: an idle app does nothing
    if (-not $script:UiPump.IsEnabled) { $script:UiPump.Start() }
}

function Start-UiJobNow($job) {
    $job.Ps = [powershell]::Create()
    $job.Ps.Runspace = $job.Rs
    [void]$job.Ps.AddScript($script:UiWorker).AddArgument($(if ($job.Text) { $job } else { $null })).AddArgument($root)
    $job.Handle = $job.Ps.BeginInvoke()
}

# take what the workers sent, a few milliseconds' worth at a time so a chatty job cannot hold the window up
function Step-UiJobs {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    for ($i = $script:UiJobs.Count - 1; $i -ge 0; $i--) {
        $j = $script:UiJobs[$i]
        $m = $null
        if (-not $j.Handle) {
            $st = "$($j.Rs.RunspaceStateInfo.State)"
            if ($st -in 'Opened', 'Broken', 'Closed') { try { Start-UiJobNow $j } catch { $j.Error = $_.Exception.Message; $script:UiJobs.RemoveAt($i); $script:UiDone.Enqueue($j); [void]$window.Dispatcher.BeginInvoke($script:UiCompleteAction) } }
            continue
        }
        while ($clock.ElapsedMilliseconds -lt 15 -and $j.Q.TryDequeue([ref]$m)) {
            try {
                if ($m.K -eq 'log') { Add-Log $m.D }
                elseif ($m.K -eq 'ask') {
                    # not from inside this tick: a dialog left open would hold up every other job
                    $script:UiAsks.Enqueue($m.D)
                    [void]$window.Dispatcher.BeginInvoke([Action]{ $a = $script:UiAsks.Dequeue(); try { $a.Yes = (Show-AppMessage $a.Text 'YesNo' $a.Icon) -eq 'Yes' } finally { [void]$a.Answered.Set() } })
                } elseif ($j.On) { & $j.On $m.K $m.D $j }
            } catch { Add-Log ('[!] ' + $_.Exception.Message) }
        }
        if (-not $j.Q.IsEmpty -or -not $j.Handle.IsCompleted) { continue }
        $script:UiJobs.RemoveAt($i)
        $script:UiDone.Enqueue($j)
        [void]$window.Dispatcher.BeginInvoke($script:UiCompleteAction)
    }
    if (-not $script:UiJobs.Count) { $script:UiPump.Stop() }
}

function Complete-UiJob {
    if (-not $script:UiDone.Count) { return }
    $j = $script:UiDone.Dequeue()
    try { if ($j.Handle) { $j.Result = @($j.Ps.EndInvoke($j.Handle)) } } catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $j.Error = $e.Message
    }
    $rs = $j.Rs
    try { $j.Ps.Dispose() } catch { }
    if ($j.Next -and "$($rs.RunspaceStateInfo.State)" -eq 'Opened') { Invoke-UiJob $j.Next $rs; return }
    if ($script:UiIdle.Count -lt 4 -and "$($rs.RunspaceStateInfo.State)" -eq 'Opened') { $script:UiIdle.Push($rs) } else { try { $rs.CloseAsync() } catch { } }
    if ($script:UiClosed) { return }
    if ($j.Log -and $j.Error) { Add-Log "[!] $($j.Error)" }
    if ($j.Then) { try { & $j.Then $j } catch { Add-Log ('[!] ' + $_.Exception.Message) } }
}
