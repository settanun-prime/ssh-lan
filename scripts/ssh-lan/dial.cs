// Opening a few thousand connections for a scan: PowerShell needs about half a millisecond for each, this needs a few hundredths.
// No "using" lines on purpose: the app compiles this file together with ui-draw.cs, so starting it costs one compile and not two
public sealed class SshLanCall {
    public string Ip; public int Port; public System.Net.Sockets.TcpClient Client; public System.Threading.Tasks.Task Task;
    public bool Open { get { try { return Task.IsCompleted && !Task.IsFaulted && !Task.IsCanceled && Client.Connected; } catch { return false; } } }
}
public static class SshLanDial {
    // every port of one machine, all at once; nothing here waits
    public static SshLanCall[] Start(string ip, int[] ports) {
        var made = new System.Collections.Generic.List<SshLanCall>(ports.Length);
        foreach (int port in ports) {
            var client = new System.Net.Sockets.TcpClient();
            try { made.Add(new SshLanCall { Ip = ip, Port = port, Client = client, Task = client.ConnectAsync(ip, port) }); }
            catch { client.Close(); }   // no socket left, or no route: that port counts as closed
        }
        return made.ToArray();
    }
    // the ones that answered (true: every one has been told yes or no by now)
    public static bool Wait(System.Collections.Generic.List<SshLanCall> calls, int from, int ms) {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        for (int i = from; i < calls.Count; i++) {
            int left = ms - (int)clock.ElapsedMilliseconds;
            try { if (!calls[i].Task.IsCompleted && (left <= 0 || !calls[i].Task.Wait(left))) return false; } catch { }
        }
        return true;
    }
    public static SshLanCall[] Answered(System.Collections.Generic.List<SshLanCall> calls) {
        var open = new System.Collections.Generic.List<SshLanCall>();
        foreach (var c in calls) if (c.Open) open.Add(c);
        return open.ToArray();
    }
    // a connection nobody answered can take a moment to let go of: that happens behind the scan, not in it.
    // Its task is looked at, or .NET reports the refused ones later as errors nobody caught
    public static void Close(System.Collections.Generic.List<SshLanCall> calls) {
        var all = calls.ToArray();
        System.Threading.Tasks.Task.Run(() => { foreach (var c in all) { try { c.Client.Close(); } catch { } try { var e = c.Task.Exception; } catch { } } });
    }
}
