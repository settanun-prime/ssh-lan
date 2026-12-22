# plays a home router on the build machine: answers UPnP, has two ports open to this PC, and writes down what it is told to do
import http.server, re, socket, sys, threading
me, log = sys.argv[1], sys.argv[2]
maps = [{"NewExternalPort": "9080", "NewProtocol": "TCP", "NewInternalPort": "80", "NewInternalClient": "192.0.2.50", "NewPortMappingDescription": "somebody else"},
        {"NewExternalPort": "9443", "NewProtocol": "TCP", "NewInternalPort": "9443", "NewInternalClient": me, "NewPortMappingDescription": "test"}]
def note(t): open(log, "a").write(t + "\n")
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def give(self, code, body):
        b = body.encode(); self.send_response(code); self.send_header("Content-Type", "text/xml"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        self.give(200, '<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device><serviceList><service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType><controlURL>/ctl</controlURL></service></serviceList></device></root>')
    def do_POST(self):
        act = self.headers["SOAPAction"].strip('"').split("#")[1]
        got = dict(re.findall(r"<(New\w+)>([^<]*)</", self.rfile.read(int(self.headers["Content-Length"])).decode()))
        out = {}
        key = lambda m: (m["NewExternalPort"], m["NewProtocol"])
        if act == "GetExternalIPAddress": out = {"NewExternalIPAddress": "192.0.2.77"}
        elif act == "GetGenericPortMappingEntry":
            i = int(got["NewPortMappingIndex"])
            if i >= len(maps): return self.give(500, "<fault/>")
            out = maps[i]
        elif act == "DeletePortMapping":
            note("DeletePortMapping %s %s" % key(got)); n = len(maps); maps[:] = [m for m in maps if key(m) != key(got)]
            if len(maps) == n: return self.give(500, "<fault/>")
        elif act == "AddPortMapping": note("AddPortMapping %s %s" % key(got)); maps.append(got)
        self.give(200, '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:%sResponse xmlns:u="urn:schemas-upnp-org:service:WANIPConnection:1">%s</u:%sResponse></s:Body></s:Envelope>' % (act, "".join("<%s>%s</%s>" % (k, v, k) for k, v in out.items()), act))
web = http.server.ThreadingHTTPServer(("0.0.0.0", 0), H)
threading.Thread(target=web.serve_forever, daemon=True).start()
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); u.bind(("", 1900))
for a in {me, *[i[4][0] for i in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)]}:
    try: u.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton("239.255.255.250") + socket.inet_aton(a))
    except OSError: pass
note("ready")
while True:
    try: data, who = u.recvfrom(2048)
    except OSError: continue
    if b"InternetGatewayDevice" in data:
        note("asked by this PC"); u.sendto(("HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: http://%s:%d/desc.xml\r\n\r\n" % (who[0], web.server_port)).encode(), who)
