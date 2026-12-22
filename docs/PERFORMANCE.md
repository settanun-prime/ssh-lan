# Performance

The limits below were taken from published guidance and fixed before any tuning. `tests/perf/` measures the app against
them on real Windows for every pull request (`.github/workflows/windows-perf.yml`), the version before (v0.6.56) first and the
current one after it on the same machine, three machines each time. A limit that is missed, or was not measured, fails the check.

## Results

| What | Before | Now | Limit | Where the limit comes from |
|---|---:|---:|---:|---|
| App start to a usable window | 962 - 1,318 | 1,266 - 1,649 | 3,000 | Microsoft: launch in 3 s or less |
| Window shown to every control ready | 1,953 - 2,381 | 106 - 112 | 3,000 | Microsoft: launch in 3 s or less |
| Click to the first change on screen | 22.1 - 27.5 | 30.6 - 32.5 | 100 | NN/g: 0.1 s feels instant; RAIL: respond within 100 ms |
| Longest freeze: first seconds after start | 1,992 - 6,064 | 109 - 133 | 200 | Microsoft: a fast interaction takes 200 ms at most |
| Longest freeze: first scan and map | 152 - 227 | 33 - 60 | 200 | same |
| Longest freeze: **Test this PC** | 150 - 259 | 47 - 178 | 200 | same |
| Longest freeze: draw a 30-device map | 194 - 295 | 46 - 62 | 200 | same |
| Longest freeze: select a device | 269 - 348 | 76 - 103 | 200 | same |
| Longest freeze: resize the window | 94 - 128 | 10 - 27 | 200 | same |
| Longest freeze: open the second window | 209 - 292 | 44 - 49 | 200 | same |
| Longest freeze: show the machines as a table | 67 - 95 | 94 - 116 | 200 | same |
| Longest freeze: open SSH to a machine that is off | 947 - 953 | 29 - 37 | 200 | same |
| Longest freeze: diagnose a machine that is off | 5,393 - 5,644 | 24 - 170 | 200 | same |
| Longest freeze: run a command on a machine that is off | 8,092 - 8,118 | 42 - 54 | 200 | same |
| Longest freeze: start an invite | 1,547 - 1,646 | 25 - 33 | 200 | same |
| Longest freeze: stop an invite | 257 - 325 | 9 - 20 | 200 | same |
| Draw a 30-device map, first time | 1,034 - 1,313 | 283 - 360 | 500 | Microsoft: a typical interaction takes 500 ms at most |
| Switch the map to groups | 485 - 578 | 84 - 113 | 500 | same |
| Switch the map to connections | 480 - 686 | 90 - 123 | 500 | same |
| Open the second window | 250 - 560 ¹ | 139 - 160 | 1,000 | Microsoft: a responsive interaction takes 1 s at most |
| Time between frames while something moves, 95th percentile | 32.3 - 32.4 | 16.5 - 16.6 | 16.7 | RAIL and Microsoft: 60 frames a second |
| First machines listed (30 pretend machines) | 16,731 - 16,783 | 160 - 236 | 1,000 | NN/g: 1 s keeps the train of thought |
| Whole scan (30 pretend machines, a /24) | 16,731 - 16,783 | 2,373 - 2,543 | 10,000 | NN/g: 10 s is the limit of attention; Microsoft: 10 s at most |
| Whole scan of the build machine's own network | 24,832 - 58,592 | 3,971 - 4,373 | 10,000 | same |
| App start to a finished map of that network | 40,146 - 78,469 | 6,064 - 7,596 | 10,000 | same |

Times are in milliseconds. Measured on December 22, 2026 at commit `d40807c`, on nine separate `windows-latest` machines from GitHub (no graphics card, no
monitor), three for each kind of measurement. Each line gives the lowest and the highest of the three, because those machines differ by up to half in speed.

¹ From an earlier run of the version before (`fa8b3df`): in this one the measuring program could not tell when its second window was open.

### What the numbers do not say

- **The window shows up 0.3 s later than before** (1.3 to 1.6 s against 1.0 to 1.3 s): the drawing code is compiled at every start, and memory is collected on a
  thread of its own. It can be used at once then, where the version before froze for 2 to 6 s after it showed.
- **The very first start** after Windows was started, or on a machine that has never run the app, can still freeze: Windows reads .NET and PowerShell from
  disk. The version before is measured first here, so it pays for most of that. A first start of the current version right after a short run of the one
  before was tried on 20 fresh machines: 19 stayed inside the limit of 200 ms, one froze for 0.7 s. Without the reading ahead described below, 10 of 10 went over it.
- **Time between frames** is as low as these machines go: a window with nothing but one moving dot gives the same number. While the progress bar slides, the dots
  on the map's lines rest and the bar is what is measured. The dots alone are reported as `frame_dots_p95_ms`, without a limit. Not measured on a PC with a
  graphics card and a monitor.
- **First seconds after the start**: when a machine is slow enough that a single collection of memory takes 0.3 s or more, `ui-bench.ps1` says so
  ("everything stood still").

### What the start was waiting for

`powershell.exe` is set to stop every thread while .NET collects memory. During the start that was a freeze of 60 to 600 ms about twice a second. These ended it:

- `scripts/launcher.cs` starts the app with `COMPlus_gcConcurrent=1`, which is what .NET gives every other desktop app: memory is collected beside the window.
- .NET cannot stop a thread that waits for the disk, so one missing piece of .NET held up the whole app for up to 1.5 s at each collection. `ReadAhead` in
  `scripts/ui-draw.cs` asks Windows for those files and the fonts whole, on a thread of its own, about 110 MB the first time and next to nothing afterwards.
- Windows' own network commands (`Get-NetIPAddress`, `Get-NetFirewallRule` and the like) take 66 to 149 MB each time a worker loads them. The start asks Windows
  for the same facts directly (`Get-SshLanNet` in `scripts/ssh-lan-common.ps1`).
- What the window draws with is loaded ahead of time on a thread of its own, one small picture after another (`ReadFonts` in `scripts/ui-draw.cs`). In one
  piece it kept the window from drawing. The table of machines is loaded the same way four seconds later.
- The live traffic counters are read every 10 seconds instead of every 2.5 while the progress bar slides: each reading made the bar stutter.

Processor use while the app sits open with a 30-device map: 154 to 164 % of one core before, 8 to 9 % now. No published limit
exists for this, so it is only reported.

## Where the limits come from

- Microsoft, [UX goals by interaction](https://learn.microsoft.com/en-us/windows/apps/performance/responsive) and
  [planning and measuring performance](https://learn.microsoft.com/en-au/windows/apps/develop/performance/planning-measuring-performance):
  fast up to 200 ms, typical up to 500 ms, responsive up to 1 s, launch up to 3 s, captive up to 10 s, animation at 60 frames a second.
- Google, [the RAIL model](https://web.dev/articles/rail): answer input within 100 ms, keep each piece of work under 50 ms, a frame every 16 ms.
- Nielsen Norman Group, [time scales in UX](https://www.nngroup.com/articles/powers-of-10-time-scales-in-ux/): 0.1 s feels instant, 1 s keeps
  the train of thought, 10 s is the limit of attention.

## How each number is taken

- Each version is started with the settings its own launcher (`scripts/launcher.cs`) gives it.
- **Longest freeze**: a second thread asks the window's thread for an answer every few milliseconds, at the priority of a mouse click. The
  longest wait it saw is the number. 95 % of the waits must also stay under 50 ms.
- **Time between frames**: the time between two of WPF's frame callbacks while the app's own progress bar moves over a 30-device map. The
  build machine's display clock runs at 64 frames a second. The same count on a window with nothing but one moving dot is recorded beside it, as the best that
  machine can do: `frame_empty_p95_ms`.
- **Scan of 30 pretend machines**: `tests/perf/fake-lan.ps1` gives the machine 30 extra addresses that answer SSH and web requests, and the
  scan has to find all 30 with their SSH banner and page title.
- Window animations are switched on for the measurement. Windows Server has them off, a PC has them on, and they cost time.

## Run it yourself

It changes network settings (30 extra addresses on a loopback adapter), so use a machine you can throw away.

```powershell
powershell -ExecutionPolicy Bypass -File tests\perf\run.ps1 -Old C:\path\to\old\version -New . -OutDir out
powershell -ExecutionPolicy Bypass -File tests\perf\check.ps1 -Dir out -Kind ui   # or launch, scan
```

`tests/perf/ui-bench.ps1` also prints which script line held the window for every wait over 100 ms.
