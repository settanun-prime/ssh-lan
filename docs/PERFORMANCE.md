# Performance

The limits below were taken from published guidance and fixed before any tuning. `tests/perf/` measures the app against
them on real Windows for every pull request (`.github/workflows/windows-perf.yml`), the version before (v0.6.56) first and the
current one after it on the same machine, three machines each time. A limit that is missed, or was not measured, fails the check.

## Results

| What | Before | Now | Limit | Where the limit comes from |
|---|---:|---:|---:|---|
| App start to a usable window | 989 - 1,272 | 1,058 - 1,393 | 3,000 | Microsoft: launch in 3 s or less |
| Window shown to every control ready | 2,183 - 4,401 | 86 - 159 | 3,000 | Microsoft: launch in 3 s or less |
| Click to the first change on screen | 18.2 - 28.4 | 21.3 - 24.1 | 100 | NN/g: 0.1 s feels instant; RAIL: respond within 100 ms |
| Longest freeze: first seconds after start | 2,298 - 3,662 | 132 - 225 (**over the limit in 2 of 3**) | 200 | Microsoft: a fast interaction takes 200 ms at most |
| Longest freeze: first scan and map | 143 - 194 | 57 - 163 | 200 | same |
| Longest freeze: **Test this PC** | 148 - 220 | 43 - 71 | 200 | same |
| Longest freeze: find SSH hosts | 1,046 - 1,110 | 44 - 58 | 200 | same |
| Longest freeze: draw a 30-device map | 228 - 459 | 47 - 62 | 200 | same |
| Longest freeze: select a device | 299 - 340 | 64 - 83 | 200 | same |
| Longest freeze: resize the window | 92 - 136 | 48 - 51 | 200 | same |
| Longest freeze: open the scan window | 201 - 248 | 79 - 123 | 200 | same |
| Longest freeze: open SSH to a machine that is off | 951 - 983 | 38 - 65 | 200 | same |
| Longest freeze: diagnose a machine that is off | 10,726 - 14,257 | 30 - 49 | 200 | same |
| Longest freeze: run a command on a machine that is off | 8,098 - 8,148 | 33 - 49 | 200 | same |
| Longest freeze: start an invite | 1,571 - 1,720 | 47 - 53 | 200 | same |
| Longest freeze: stop an invite | 250 - 328 | 51 - 54 | 200 | same |
| Draw a 30-device map, first time | 1,051 - 1,402 | 402 - 531 (**over the limit in 1 of 3**) | 500 | Microsoft: a typical interaction takes 500 ms at most |
| Switch the map to groups | 441 - 605 | 119 - 160 | 500 | same |
| Switch the map to connections | 486 - 725 | 186 - 250 | 500 | same |
| Open the scan window | 250 - 560 | 130 - 156 | 1,000 | Microsoft: a responsive interaction takes 1 s at most |
| Time between frames while something moves, 95th percentile | 32.3 - 32.5 | 29.5 - 31.5 (**over the limit in 3 of 3**) | 16.7 | RAIL and Microsoft: 60 frames a second |
| First machines listed (30 pretend machines) | 16,715 - 16,883 | 405 - 567 | 1,000 | NN/g: 1 s keeps the train of thought |
| Whole scan (30 pretend machines, a /24) | 16,715 - 16,883 | 2,448 - 2,767 | 10,000 | NN/g: 10 s is the limit of attention; Microsoft: 10 s at most |
| Whole scan of the build machine's own network | 20,670 - 42,967 | 4,607 - 4,780 | 10,000 | same |
| App start to a finished map of that network | 34,514 - 52,713 | 7,971 - 10,094 (**over the limit in 1 of 3**) | 10,000 | same |

Times are in milliseconds. Measured on December 22, 2026 at commit `fa8b3df`, on three separate `windows-latest` machines from GitHub (no graphics
card, no monitor). Each line gives the lowest and the highest of the three, because those machines differ by up to half in speed.

### What the numbers do not say

- **The very first start** after Windows was started, or on a machine that has never run the app, still freezes for 0.3 to 2.8 seconds: Windows reads .NET and
  PowerShell from disk. The version before is measured first here, so it pays for that and the current one does not. Tried on 15 machines that had
  not run the version before to the end: 11 inside every limit of the window, 4 with one or two freezes of 0.24 to 0.5 s.
- **Time between frames** is as low as these machines go: a window with nothing but one moving dot gives the same number. While the progress bar slides, the dots
  on the map's lines rest and the bar is what is measured. The dots alone are reported as `frame_dots_p95_ms`, without a limit. Not measured on a PC with a
  graphics card and a monitor.
- **First seconds after the start**: about 1 start in 15 still has one freeze above the limit on these machines, when a single collection of memory takes 0.3 s
  or more. `ui-bench.ps1` says so when it happens ("everything stood still").

### What the start was waiting for

`powershell.exe` is set to stop every thread while .NET collects memory. During the start that was a freeze of 60 to 600 ms about twice a second. These ended it:

- `scripts/launcher.cs` starts the app with `COMPlus_gcConcurrent=1`, which is what .NET gives every other desktop app: memory is collected beside the window.
- Windows' own network commands (`Get-NetIPAddress`, `Get-NetFirewallRule` and the like) take 66 to 149 MB each time a worker loads them. The start asks Windows
  for the same facts directly (`Get-SshLanNet` in `scripts/ssh-lan-common.ps1`).
- What the window draws with is loaded ahead of time on a thread of its own, one small picture after another (`ReadFonts` in `scripts/ui-draw.cs`). In one
  piece it kept the window from drawing. The table of machines is loaded the same way four seconds later.
- The live traffic counters are read every 10 seconds instead of every 2.5 while the progress bar slides: each reading made the bar stutter.

Processor use while the app sits open with a 30-device map: 120 to 177 % of one core before, 10 to 13 % now. No published limit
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
