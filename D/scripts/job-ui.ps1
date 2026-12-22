# background work for the windows, dot-sourced by app.ps1. The window's own thread only draws and answers clicks:
# anything that asks Windows, the network or another program runs in a worker, and its result comes back here.
# A worker is a runspace that keeps the app's functions loaded, so the next job starts at once.
$script:UiJobs = New-Object 'System.Collections.Generic.List[object]'
$script:UiIdle = New-Object 'System.Collections.Generic.List[object]'
$script:UiKnows = @{}   # which work each worker has done before, by the worker's id
$script:UiDone = New-Object 'System.Collections.Generic.Queue[object]'
$script:UiAsks = New-Object 'System.Collections.Generic.Queue[object]'
$script:UiPump = $null
# made once: PowerShell compiles a script block every time it is turned into a delegate, about a millisecond on the window's thread
$script:UiCompleteAction = [Action]{ Complete-UiJob }
# making a runspace loads parts of PowerShell from disk, so not even that happens on the window's thread
$script:UiMakeRunspace = [Delegate]::CreateDelegate([Func[System.Management.Automation.Runspaces.Runspace]], [runspacefactory].GetMethod('CreateRunspace', [Type[]]@()))
$script:UiWarming = New-Object 'System.Collections.Generic.Queue[object]'   # workers still loading, that nobody has asked for yet

# runs in the worker. The work arrives as text: a script block keeps belonging to the thread that made it.
# The values in With are set after the app's files are loaded, because ssh-lan.ps1 has parameters of its own (Range, Target,
# Alias, Mac...) and loading it empties a variable of the same name
$script:UiWorker = @'
param($Job, $Root)
$ErrorActionPreference = 'Stop'
if (-not $global:SshLanUiWorker) {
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
# behind the window's own drawing when both want the processor, unless someone is looking at the empty place the answer goes in
try { [Threading.Thread]::CurrentThread.Priority = $(if ($Job -and $Job.Quick) { 'Normal' } else { 'BelowNormal' }) } catch { }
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
# -Log: every line the work writes goes to the log instead of .Result. -Quick: a short piece of work the person is waiting for
function Start-UiWork([scriptblock]$Work, [hashtable]$With = @{}, [scriptblock]$Then = $null, [scriptblock]$On = $null, [switch]$Log, [switch]$Quick) {
    $job = @{
        Text = "$Work"; With = $With; Then = $Then; On = $On; Log = [bool]$Log; Quick = [bool]$Quick; Out = [hashtable]::Synchronized(@{})
        Q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'; Result = @(); Error = ''; Rs = $null; Making = $null; Ps = $null; Handle = $null; Next = $null; Started = [datetime]::Now
    }
    # a worker that is still loading takes the job as the next thing it does: sooner than a new one could
    if ($Work -and -not $script:UiIdle.Count -and $script:UiWarming.Count) {
        $w = $script:UiWarming.Dequeue()
        if (-not $w.Handle -or -not $w.Handle.IsCompleted) { $w.Next = $job; return $job }
    }
    Invoke-UiJob $job (Get-UiWorker $job.Text)
    return $job
}

# a free worker, or nothing. PowerShell reads and compiles a function again in every worker that meets it, so the same picture took one that
# had drawn it before half as long as one that had not: work goes back to the worker that knows it, anything new to the one that knows least
function Get-UiWorker([string]$Text = '') {
    for ($i = $script:UiIdle.Count - 1; $i -ge 0; $i--) {
        if ("$($script:UiIdle[$i].RunspaceStateInfo.State)" -ne 'Opened') { $script:UiKnows.Remove($script:UiIdle[$i].InstanceId); $script:UiIdle.RemoveAt($i) }
    }
    $best = -1; $least = [int]::MaxValue
    for ($i = $script:UiIdle.Count - 1; $i -ge 0; $i--) {
        $knows = $script:UiKnows[$script:UiIdle[$i].InstanceId]
        if ($Text -and $knows -and $knows.ContainsKey($Text)) { $best = $i; break }
        $n = if ($knows) { $knows.Count } else { 0 }
        if ($n -lt $least) { $least = $n; $best = $i }
    }
    if ($best -lt 0) { return $null }
    $rs = $script:UiIdle[$best]; $script:UiIdle.RemoveAt($best)
    return $rs
}

function Invoke-UiJob($job, $rs) {
    $job.Rs = $rs
    # none free: one is made and opened in the background (30-150 ms) and the job starts when it is ready (Step-UiJobs)
    if (-not $rs) { $job.Making = [Threading.Tasks.Task[System.Management.Automation.Runspaces.Runspace]]::Factory.StartNew($script:UiMakeRunspace) }
    $script:UiJobs.Add($job)
    if ($rs -and "$($rs.RunspaceStateInfo.State)" -eq 'Opened') { Start-UiJobNow $job }
    if (-not $script:UiPump) {
        # Input, not the usual Background: while something moves on screen WPF can leave Background work waiting for seconds
        $script:UiPump = [System.Windows.Threading.DispatcherTimer]::new([System.Windows.Threading.DispatcherPriority]::Input)
        $script:UiPump.Interval = [TimeSpan]::FromMilliseconds(15)
        # at the end of the line, as in Add-UiLater below: a click that came in during a slow piece of drawing goes before this
        $script:UiPumpAction = [Action]{ if ($script:UiJobs.Count -and -not $script:UiClosed) { Step-UiJobs } }
        $script:UiPump.Add_Tick({ [void]$script:UiPump.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Input, $script:UiPumpAction) })
    }
    # ticks only while something is running: an idle app does nothing
    if (-not $script:UiPump.IsEnabled) { $script:UiPump.Start() }
}

# things to do on the window's own thread soon but not now: one at a time with a pause between them, so that a click or a frame that
# came in meanwhile goes first. Starting the app is a dozen of these, and in one go they were a freeze of 0.2-0.5 s
$script:UiLater = New-Object 'System.Collections.Generic.Queue[object]'
$script:UiLaterTimer = $null
function Add-UiLater([scriptblock]$Do, $Arg = $null) {
    $script:UiLater.Enqueue(@{ Do = $Do; Arg = $Arg })
    if (-not $script:UiLaterTimer) {
        $script:UiLaterTimer = [System.Windows.Threading.DispatcherTimer]::new([System.Windows.Threading.DispatcherPriority]::Input)
        $script:UiLaterTimer.Interval = [TimeSpan]::FromMilliseconds(15)
        # at the end of the line, not from inside the tick: after a slow drawing the timer is due at once, ahead of a click that came in during it
        $script:UiLaterAction = [Action]{
            if (-not $script:UiLater.Count) { return }
            $x = $script:UiLater.Dequeue()
            try { & $x.Do $x.Arg } catch { Add-Log ('[!] ' + $_.Exception.Message) }
            if ($script:UiLater.Count -and -not $script:UiClosed) { $script:UiLaterTimer.Start() }
        }
        $script:UiLaterTimer.Add_Tick({ $script:UiLaterTimer.Stop(); [void]$script:UiLaterTimer.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Input, $script:UiLaterAction) })
    }
    if (-not $script:UiLaterTimer.IsEnabled) { $script:UiLaterTimer.Start() }
}

# A timer of WPF whose tick ended in an error never ticks again, and still says it is on. One such error in the timer above and every job
# would look as if it ran for ever. So after an error nobody caught, all timers that should be running are started again
function Restart-UiTimers {
    foreach ($v in Get-Variable -Scope Script) { $t = $v.Value; if ($t -is [System.Windows.Threading.DispatcherTimer] -and $t.IsEnabled -and -not $script:UiClosed) { $t.Stop(); $t.Start() } }
}

# told to stop, not waited for: it ends when the call it sits in lets go
function Stop-UiWork($job) {
    if (-not $job) { return }
    $job.Stopped = $true
    if (-not $job.Ps) { $job.Text = "throw 'หยุดแล้ว'" }
    try { if ($job.Ps) { [void]$job.Ps.BeginStop($null, $null) } } catch { }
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
            if (-not $j.Rs -and -not $j.Making.IsCompleted) { continue }
            if (-not $j.Rs -and -not $j.Making.IsFaulted) {
                $j.Rs = $j.Making.Result
                $j.Rs.ApartmentState = 'STA'; $j.Rs.ThreadOptions = 'ReuseThread'
                $j.Rs.OpenAsync()
                continue
            }
            $st = if ($j.Rs) { "$($j.Rs.RunspaceStateInfo.State)" } else { 'Broken' }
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
        $j.Error = $(if ($j.Stopped) { 'หยุดแล้ว' } else { $e.Message })
    }
    $rs = $j.Rs
    try { $j.Ps.Dispose() } catch { }
    if ($j.Next -and "$($rs.RunspaceStateInfo.State)" -eq 'Opened') { Invoke-UiJob $j.Next $rs; return }
    if ($rs -and "$($rs.RunspaceStateInfo.State)" -eq 'Opened') {
        if ($j.Text) { if (-not $script:UiKnows[$rs.InstanceId]) { $script:UiKnows[$rs.InstanceId] = @{} }; $script:UiKnows[$rs.InstanceId][$j.Text] = $true }
        $script:UiIdle.Add($rs)
        # four are kept: the one that knows least goes
        $rs = if ($script:UiIdle.Count -gt 4) { Get-UiWorker }
    }
    if ($rs) { $script:UiKnows.Remove($rs.InstanceId); try { $rs.CloseAsync() } catch { } }
    if ($script:UiClosed) { return }
    if ($j.Log -and $j.Error) { Add-Log "[!] $($j.Error)" }
    if ($j.Then) { try { & $j.Then $j } catch { Add-Log ('[!] ' + $_.Exception.Message) } }
}
