# A pretend LAN on the loopback adapter, for measuring the scan with no real devices: N addresses that answer ping, an SSH banner
# on 22 and a small web page on 80, each after a realistic delay. Needs admin. Used only by the measurements, never by the app.
param([int]$Hosts = 30, [string]$Base = '10.99.0', [int]$DelayMs = 150, [switch]$AddressesOnly)
$ErrorActionPreference = 'Stop'
if (-not $AddressesOnly) { foreach ($s in 'W3SVC', 'sshd') { Get-Service $s -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' } | Stop-Service -Force } }
# one netsh for all of them: New-NetIPAddress takes seconds for each address
$list = [IO.Path]::GetTempFileName()
1..$Hosts | ForEach-Object { "interface ipv4 add address 1 $Base.$_ 255.255.255.255 store=active skipassource=false" } | Set-Content -LiteralPath $list -Encoding ascii
netsh -f $list | Out-Null
Remove-Item -LiteralPath $list
if ($AddressesOnly) { return }
Add-Type -TypeDefinition @'
using System; using System.Net; using System.Net.Sockets; using System.Text; using System.Threading;
public static class FakeLan {
  public static void Serve(int port, string reply, bool readFirst, int delay) {
    var l = new TcpListener(IPAddress.Any, port); l.Start(200);
    var t = new Thread(() => { while (true) { var c = l.AcceptTcpClient(); ThreadPool.QueueUserWorkItem(_ => {
      try { var s = c.GetStream(); if (readFirst) { s.ReadTimeout = 2000; s.Read(new byte[2048], 0, 2048); }
        Thread.Sleep(delay); var b = Encoding.ASCII.GetBytes(reply); s.Write(b, 0, b.Length); Thread.Sleep(readFirst ? 0 : 300); }
      catch { } finally { c.Close(); } }); } });
    t.IsBackground = true; t.Start();
  }
}
'@
[Threading.ThreadPool]::SetMinThreads(128, 128) | Out-Null
[FakeLan]::Serve(22, "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13`r`n", $false, $DelayMs)
$body = '<html><head><title>Fake device</title></head></html>'
[FakeLan]::Serve(80, "HTTP/1.0 200 OK`r`nServer: fake`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n$body", $true, $DelayMs)
'ready'
while ($true) { Start-Sleep -Seconds 1 }
