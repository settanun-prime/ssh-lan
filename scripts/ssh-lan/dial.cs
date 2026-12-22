// The connections of a scan. Opening one takes Windows up to a millisecond, and a busy network needs thousands: they are opened from
// here on a few threads at once, while the scan goes on listening for the machines that have not answered yet.
// No "using" lines on purpose: the app compiles this file together with ui-draw.cs, so starting it costs one compile and not two
public sealed class SshLanCall {
    public string Ip; public int Port; public System.Net.Sockets.TcpClient Client; public System.Threading.Tasks.Task Task;
    public bool Open { get { try { return Task.IsCompleted && !Task.IsFaulted && !Task.IsCanceled && Client.Connected; } catch { return false; } } }
}
public sealed class SshLanSweep {
    readonly System.Collections.Concurrent.ConcurrentQueue<System.Collections.Generic.KeyValuePair<string, int[]>> todo = new System.Collections.Concurrent.ConcurrentQueue<System.Collections.Generic.KeyValuePair<string, int[]>>();
    readonly System.Collections.Generic.List<SshLanCall> all = new System.Collections.Generic.List<SshLanCall>(), fresh = new System.Collections.Generic.List<SshLanCall>();
    readonly System.Collections.Generic.HashSet<int> talks; readonly int most = System.Math.Max(2, System.Math.Min(8, System.Environment.ProcessorCount));
    int left, running, looked; volatile bool closed;
    // talks = the ports that are listened to once they answer (Fresh hands them out)
    public SshLanSweep(int[] talks) { this.talks = new System.Collections.Generic.HashSet<int>(talks); }
    // machines whose connections are not all on their way yet
    public int Left { get { return System.Threading.Volatile.Read(ref left); } }
    // every port of one machine; returns at once
    public void Machine(string ip, int[] ports) {
        System.Threading.Interlocked.Increment(ref left);
        todo.Enqueue(new System.Collections.Generic.KeyValuePair<string, int[]>(ip, ports));
        if (System.Threading.Interlocked.Increment(ref running) <= most) System.Threading.Tasks.Task.Run((System.Action)Work);
        else System.Threading.Interlocked.Decrement(ref running);
    }
    void Work() {
        System.Collections.Generic.KeyValuePair<string, int[]> m;
        do {
            while (todo.TryDequeue(out m)) { try { if (!closed) Dial(m.Key, m.Value); } finally { System.Threading.Interlocked.Decrement(ref left); } }
            System.Threading.Interlocked.Decrement(ref running);
            // one more may have come in just before this thread signed off
        } while (!todo.IsEmpty && System.Threading.Interlocked.Increment(ref running) > 0);
    }
    void Dial(string ip, int[] ports) {
        foreach (int port in ports) {
            var client = new System.Net.Sockets.TcpClient(); SshLanCall call;
            try { call = new SshLanCall { Ip = ip, Port = port, Client = client, Task = client.ConnectAsync(ip, port) }; }
            catch { client.Close(); continue; }   // no socket left, or no route: that port counts as closed
            lock (all) { all.Add(call); if (talks.Contains(port)) fresh.Add(call); }
        }
    }
    public SshLanCall[] Fresh() { lock (all) { var a = fresh.ToArray(); fresh.Clear(); return a; } }
    // true: every machine has been dialled and every port has said yes or no
    public bool Wait(int ms) {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        while (true) {
            if (Left == 0) { SshLanCall next = null; lock (all) { while (looked < all.Count && all[looked].Task.IsCompleted) looked++; if (looked < all.Count) next = all[looked]; } if (next == null) return true; }
            if (clock.ElapsedMilliseconds >= ms) return false;
            System.Threading.Thread.Sleep(5);
        }
    }
    public SshLanCall[] Answered() { lock (all) { return System.Linq.Enumerable.ToArray(System.Linq.Enumerable.Where(all, c => c.Open)); } }
    // a connection nobody answered can take a moment to let go of: that happens behind the scan, not in it.
    // Its task is looked at, or .NET reports the refused ones later as errors nobody caught
    public void Close() {
        closed = true; SshLanCall[] a; lock (all) { a = all.ToArray(); }
        System.Threading.Tasks.Task.Run(() => { foreach (var c in a) { try { c.Client.Close(); } catch { } try { var e = c.Task.Exception; } catch { } } });
    }
}
