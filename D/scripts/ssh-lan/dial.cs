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

// What a machine is, from what is known about it, and every name it goes by: asked for each machine each time the map is drawn. As
// PowerShell it cost 3 ms a machine, and a third of a second of processor time once more when PowerShell compiled it, at the very
// moment a map was being drawn
public sealed class SshLanKind {
    readonly System.Text.RegularExpressions.Regex[] names; readonly string[] kinds;
    static readonly System.Text.RegularExpressions.Regex computer = new System.Text.RegularExpressions.Regex("windows|ubuntu|debian|fedora|linux|macos", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    // names[i] = a pattern a machine's name is held against, kinds[i] = what it is then
    public SshLanKind(string[] names, string[] kinds) {
        this.kinds = kinds;
        this.names = System.Array.ConvertAll(names, x => new System.Text.RegularExpressions.Regex(x, System.Text.RegularExpressions.RegexOptions.IgnoreCase));
    }
    static bool Is(string a, params string[] any) { foreach (var b in any) if (string.Equals(a, b, System.StringComparison.OrdinalIgnoreCase)) return true; return false; }
    static string[] Say(string kind, string why) { return new string[] { kind, why }; }
    static string Open(int[] ports, params int[] any) {
        var hit = new System.Collections.Generic.List<string>(); foreach (var x in any) if (System.Array.IndexOf(ports, x) >= 0) hit.Add(x.ToString());
        return hit.Count == 0 ? null : string.Join(", ", hit.ToArray());
    }
    // an address the machine made up for itself (phones do) instead of the one its maker gave it
    public static bool RandomMac(string mac) { return mac != null && mac.Length > 1 && "26AEae".IndexOf(mac[1]) >= 0; }
    // { kind, why }: the first proof wins, ports before names before the system
    public string[] Of(int[] ports, string name, string alias, string peerName, string peerOs, string factsOs, string os, int ttl, string mac) {
        string hit;
        if ((hit = Open(ports, 631, 9100, 515)) != null) return Say("printer", "พอร์ต " + hit);
        if (Open(ports, 554) != null) return Say("camera", "พอร์ต 554 (RTSP)");
        if ((hit = Open(ports, 8008, 8009, 7000)) != null) return Say("tv", "พอร์ต " + hit);
        if ((hit = Open(ports, 5000, 5001)) != null && Open(ports, 445) != null) return Say("nas", "พอร์ต " + hit + " + 445");
        if ((hit = Open(ports, 502, 102, 44818)) != null) return Say("plc", "พอร์ต " + hit);
        if (name != null && name.StartsWith("HMI", System.StringComparison.OrdinalIgnoreCase)) return Say("hmi", "ชื่อขึ้นต้น HMI");
        if (Is(peerOs, "android", "ios")) return Say("phone", "Tailscale: OS = " + peerOs);
        for (int i = 0; i < names.Length; i++)
            foreach (var x in new string[] { name, alias, peerName }) if (!string.IsNullOrEmpty(x) && names[i].IsMatch(x)) return Say(kinds[i], "ชื่อเครื่อง " + x);
        if (Is(peerOs, "windows", "linux", "macos")) return Say("computer", "Tailscale: OS = " + peerOs);
        string has = string.IsNullOrEmpty(factsOs) ? os : factsOs;
        if (!string.IsNullOrEmpty(has) && computer.IsMatch(has)) return Say("computer", "ระบบ " + has + " (แบนเนอร์ SSH / พอร์ต)");
        // Windows answers ping with TTL 128 (less a few hops); phones, Linux and most gadgets start at 64
        if (ttl > 64 && ttl <= 128 && !RandomMac(mac)) return Say("computer", "ping TTL " + ttl + " (Windows)");
        if (RandomMac(mac) && ports.Length == 0) return Say("phone", "MAC สุ่ม และไม่มีพอร์ตเปิด");
        return Say("unknown", "ไม่มีหลักฐาน");
    }
    // each name once, the surest first: what the machine itself reports, then DNS / NetBIOS, then Tailscale, and the name in ~/.ssh/config last
    public static object[] Names(string reported, string name, string from, string peer, string alias) {
        var list = new System.Collections.Generic.List<object>(); var seen = new System.Collections.Generic.HashSet<string>(System.StringComparer.OrdinalIgnoreCase);
        bool config = Is(from, "~/.ssh/config");
        System.Action<string, string> add = (n, f) => {
            if (string.IsNullOrEmpty(n) || !seen.Add(n)) return;
            var h = new System.Collections.Hashtable(System.StringComparer.OrdinalIgnoreCase); h["name"] = n; h["from"] = f; list.Add(h);
        };
        add(reported, "ชื่อที่เครื่องรายงาน (audit)");
        if (!config) add(name, string.IsNullOrEmpty(from) ? "สแกน" : from);
        add(peer, "Tailscale"); add(alias, "~/.ssh/config");
        if (config) add(name, "~/.ssh/config");
        return list.ToArray();
    }
}

// The rows of machines under the router: where each one stands, its cable, and the lines the cables hang from
public static class SshLanRows {
    static object[] At(int x, int y) { return new object[] { x, y }; }
    static System.Collections.Hashtable Bag(params object[] a) {
        var h = new System.Collections.Hashtable(System.StringComparer.OrdinalIgnoreCase); for (int i = 0; i < a.Length; i += 2) h[(string)a[i]] = a[i + 1]; return h;
    }
    public static void Lay(string router, string[] keys, string[] links, bool[] self, bool[] ssh, bool[] online, int width, int per, int top, int w, int h, int centre, int under,
        System.Collections.Generic.List<object> place, System.Collections.Generic.List<object> edges, System.Collections.Generic.List<object> trunk) {
        for (int r = 0; r * per < keys.Length; r++) {
            int n = System.Math.Min(per, keys.Length - r * per), y = top + r * (h + 80), bus = y - 34; double step = (double)width / (n + 1);
            var xs = new int[n]; for (int c = 0; c < n; c++) xs[c] = (int)System.Math.Round(step * (c + 1));
            trunk.Add(new object[] { At(System.Math.Min(centre, xs[0]), bus), At(System.Math.Max(centre, xs[n - 1]), bus) });
            for (int c = 0; c < n; c++) {
                int i = r * per + c, x = xs[c];
                place.Add(Bag("Key", keys[i], "X", x - w / 2, "Y", y, "W", w, "H", h));
                edges.Add(Bag("From", router, "To", keys[i], "Style", links[i], "Ssh", ssh[i], "Online", online[i], "PeerIp", "", "FlowKey", self[i] ? "nic" : "lan:" + keys[i],
                    "X1", x, "Y1", bus, "X2", x, "Y2", y, "Points", new object[] { At(centre, under), At(centre, bus), At(x, bus), At(x, y) }));
            }
        }
    }
}
