// stands in for tailscale.exe on the build machine, which is in no tailnet: a phone offering to be the way out and one PC
using System; using System.IO;
static class T {
    static int Main(string[] a) {
        string log = Environment.GetEnvironmentVariable("SSHLAN_TEST_TS") ?? Path.Combine(Path.GetTempPath(), "sshlan-ts.log"); string all = string.Join(" ", a);
        if (all.StartsWith("set")) File.AppendAllText(log, all + "\r\n");
        if (all.StartsWith("status")) Console.WriteLine("{\"BackendState\":\"Running\",\"Self\":{\"HostName\":\"self\",\"DNSName\":\"self.test.ts.net.\",\"OS\":\"windows\",\"Online\":true,\"TailscaleIPs\":[\"100.100.0.1\"]},\"Peer\":{" +
            "\"a\":{\"HostName\":\"test-phone\",\"DNSName\":\"test-phone.test.ts.net.\",\"OS\":\"android\",\"Online\":true,\"ExitNodeOption\":true,\"TailscaleIPs\":[\"100.100.0.2\"],\"RxBytes\":10,\"TxBytes\":10}," +
            "\"b\":{\"HostName\":\"test-pc\",\"DNSName\":\"test-pc.test.ts.net.\",\"OS\":\"windows\",\"Online\":true,\"TailscaleIPs\":[\"100.100.0.3\"],\"Addrs\":[\"10.77.0.11:41641\"],\"RxBytes\":10,\"TxBytes\":10}}}");
        else if (all.StartsWith("ip")) Console.WriteLine("100.100.0.1");
        else if (all.StartsWith("netcheck")) Console.WriteLine("Report:\r\n\t* UDP: true\r\n\t* IPv4: yes, 192.0.2.77:41641");
        return 0;
    }
}
