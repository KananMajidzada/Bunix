import select
import socket
import struct
import threading
import time

GUEST = "10.0.2.15"
GATEWAY = "10.0.2.2"
DNS = "10.0.2.3"
MAC = bytes.fromhex("52550a000202")
FIN, SYN, RST, PSH, ACK = 1, 2, 4, 8, 16


def ip4(text):
    return socket.inet_aton(text)


def checksum(data):
    if len(data) & 1:
        data += b"\0"
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def after(a, b):
    return 0 < ((a - b) & 0xFFFFFFFF) < 0x80000000


class Conn:
    MSS = 1460

    def __init__(self, wire, key, iss, seq, wnd, sock):
        self.wire, self.key, self.sock = wire, key, sock
        self.una = iss
        self.nxt = iss + 1
        self.rcv = (seq + 1) & 0xFFFFFFFF
        self.wnd = wnd
        self.out = b""
        self.open = False
        self.eof = self.fin = self.peer_fin = False
        self.stamp = time.time()

    def flight(self):
        return (self.nxt - self.una) & 0xFFFFFFFF

    def send(self, flags, seq=None, data=b""):
        self.wire.tcp(self.key, self.nxt if seq is None else seq, self.rcv,
                      flags, data)

    def pump(self):
        while self.open:
            sent = self.flight() - (1 if self.fin else 0)
            n = min(self.MSS, len(self.out) - sent, self.wnd - sent)
            if n <= 0:
                break
            self.send(ACK | PSH, data=self.out[sent:sent + n])
            self.nxt = (self.nxt + n) & 0xFFFFFFFF
        if (self.open and self.eof and not self.fin
                and self.flight() == len(self.out)):
            self.send(ACK | FIN)
            self.nxt = (self.nxt + 1) & 0xFFFFFFFF
            self.fin = True

    def retry(self):
        if not self.flight() or time.time() - self.stamp < 0.25:
            return
        self.stamp = time.time()
        if not self.open:
            self.send(SYN | ACK, seq=self.una)
            return
        self.nxt = self.una
        self.fin = False
        self.pump()

    def input(self, seq, ack, flags, wnd, data):
        self.wnd = wnd
        if after(ack, self.una):
            n = (ack - self.una) & 0xFFFFFFFF
            if not self.open:
                self.open = True
                n -= 1
            self.una = ack
            if after(ack, self.nxt):
                self.nxt = ack
            self.out = self.out[n:]
            self.stamp = time.time()
        got = False
        if data and seq == self.rcv:
            self.rcv = (self.rcv + len(data)) & 0xFFFFFFFF
            seq = self.rcv
            got = True
            try:
                self.sock.sendall(data)
            except OSError:
                self.eof = True
        if flags & FIN and seq + (0 if got else len(data)) == self.rcv \
                and not self.peer_fin:
            self.rcv = (self.rcv + 1) & 0xFFFFFFFF
            self.peer_fin = True
            try:
                self.sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass
        if data or flags & FIN:
            self.send(ACK)
        self.pump()


class Wire:
    def __init__(self, names=None, services=None, lease=3600):
        self.names = dict(names or {})
        self.services = dict(services or {})
        self.lease = lease
        self.offer = GUEST
        self.nak = False
        self.dhcp_seen = []
        self.dns_seen = []
        self.dns_hook = None
        self.drop_in = lambda kind, n: False
        self.drop_out = lambda kind, n: False
        self.swap_out = lambda n: False
        self.held = None
        self.count_in = self.count_out = 0
        self.guest_mac = b"\xff" * 6
        self.conns = {}
        self.segments = []
        self.icmp = []
        self.udp_seen = []
        self.arp_seen = 0
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        spare = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        spare.bind(("127.0.0.1", 0))
        self.peer = spare.getsockname()
        spare.close()
        self.stop = False
        self.thread = threading.Thread(target=self.loop, daemon=True)

    def args(self, device="e1000"):
        return ("-netdev", "socket,id=n0,udp=127.0.0.1:%d,localaddr=127.0.0.1:%d"
                % (self.sock.getsockname()[1], self.peer[1]),
                "-device", device + ",netdev=n0")

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.stop = True
        self.thread.join()
        for conn in self.conns.values():
            conn.sock.close()
        self.sock.close()

    def frame(self, kind, data, dst=None):
        self.sock.sendto((dst or self.guest_mac) + MAC
                         + struct.pack("!H", kind) + data, self.peer)

    def ip(self, src, dst, proto, data):
        head = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(data), 1, 0, 64,
                           proto, 0, ip4(src), ip4(dst))
        head = head[:10] + struct.pack("!H", checksum(head)) + head[12:]
        self.frame(0x0800, head + data)

    def udp(self, src, sport, dst, dport, data):
        self.ip(src, dst, 17, struct.pack("!HHHH", sport, dport,
                                          8 + len(data), 0) + data)

    def tcp(self, key, seq, ack, flags, data=b"", wnd=65535):
        server, port, gport = key
        opts = struct.pack("!BBH", 2, 4, Conn.MSS) if flags & SYN else b""
        seg = struct.pack("!HHIIBBHHH", port, gport, seq & 0xFFFFFFFF, ack,
                          (20 + len(opts)) << 2, flags, wnd, 0, 0)
        seg += opts + data
        pseudo = ip4(server) + ip4(self.offer) + struct.pack("!BBH", 0, 6,
                                                             len(seg))
        seg = seg[:16] + struct.pack("!H", checksum(pseudo + seg)) + seg[18:]
        if data:
            self.count_out += 1
            if self.drop_out("data", self.count_out):
                return
            if self.held is None and self.swap_out(self.count_out):
                self.held = (server, seg)
                return
        self.ip(server, self.offer, 6, seg)
        if data and self.held:
            server, seg = self.held
            self.held = None
            self.ip(server, self.offer, 6, seg)

    def loop(self):
        while not self.stop:
            socks = {c.sock: c for c in self.conns.values()
                     if c.open and not c.eof and len(c.out) < 262144}
            ready, _, _ = select.select([self.sock] + list(socks), [], [],
                                        0.05)
            for s in ready:
                if s is self.sock:
                    self.input(self.sock.recv(65536))
                    continue
                conn = socks[s]
                try:
                    data = s.recv(65536)
                except OSError:
                    data = b""
                conn.eof = not data
                conn.out += data
                conn.pump()
            for conn in list(self.conns.values()):
                conn.retry()

    def input(self, f):
        if len(f) < 14:
            return
        kind = struct.unpack("!H", f[12:14])[0]
        self.guest_mac = f[6:12]
        if kind == 0x0806:
            self.arp(f[14:])
        elif kind == 0x0800:
            ihl = (f[14] & 15) * 4
            total = struct.unpack("!H", f[16:18])[0]
            src = socket.inet_ntoa(f[26:30])
            dst = socket.inet_ntoa(f[30:34])
            body = f[14 + ihl:14 + total]
            if f[23] == 1:
                self.icmp_in(src, dst, body)
            elif f[23] == 6:
                self.tcp_in(dst, body)
            elif f[23] == 17:
                self.udp_in(src, dst, body)

    def arp(self, p):
        self.arp_seen += 1
        if p[6:8] != b"\0\1" or p[24:28] == ip4(self.offer):
            return
        self.frame(0x0806, p[:6] + b"\0\2" + MAC + p[24:28] + p[8:14]
                   + p[14:18])

    def icmp_in(self, src, dst, p):
        self.icmp.append((dst, p))
        if p[0] == 8:
            body = b"\0\0\0\0" + p[4:]
            body = body[:2] + struct.pack("!H", checksum(body)) + body[4:]
            self.ip(dst, src, 1, body)

    def udp_in(self, src, dst, p):
        sport, dport = struct.unpack("!HH", p[:4])
        data = p[8:]
        if dport == 67:
            self.dhcp(src, data)
        elif dport == 53:
            self.dns(src, sport, dst, data)
        else:
            self.udp_seen.append((dst, dport, data))
            if dport == 7:
                self.udp(dst, 7, src, sport, data)

    def dhcp(self, src, p):
        opts, at = {}, 240
        while at < len(p) and p[at] != 255:
            opts[p[at]] = p[at + 2:at + 2 + p[at + 1]]
            at += 2 + p[at + 1]
        kind = opts[53][0]
        self.dhcp_seen.append((kind, src, socket.inet_ntoa(p[12:16]), opts))
        reply = 2 if kind == 1 else 6 if self.nak else 5
        self.nak = False if kind == 3 else self.nak
        out = b"\2\1\6\0" + p[4:8] + b"\0\0\x80\0" + p[12:16]
        out += ip4("0.0.0.0" if reply == 6 else self.offer) + ip4(GATEWAY)
        out += b"\0" * 4 + p[28:44] + b"\0" * 192 + b"\x63\x82\x53\x63"
        out += bytes([53, 1, reply, 54, 4]) + ip4(GATEWAY)
        if reply != 6:
            out += b"\1\4\xff\xff\xff\0" + b"\3\4" + ip4(GATEWAY)
            out += b"\6\4" + ip4(DNS) + b"\x33\4"
            out += struct.pack("!I", self.lease)
        self.udp(GATEWAY, 67, "255.255.255.255", 68, out + b"\xff")

    def dns(self, src, sport, server, q):
        labels, at = [], 12
        while q[at]:
            labels.append(q[at + 1:at + 1 + q[at]].decode())
            at += q[at] + 1
        name = ".".join(labels)
        self.dns_seen.append(name)
        ask = q[12:at + 5]
        if self.dns_hook:
            replies = self.dns_hook(name, q, ask)
            if replies is not None:
                for r in replies:
                    self.udp(server, 53, src, sport, r)
                return
        addr = self.names.get(name)
        if not addr:
            reply = q[:2] + b"\x81\x83\0\1\0\0\0\0\0\0" + ask
        else:
            reply = (q[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + ask
                     + b"\xc0\x0c\0\1\0\1\0\0\0\x3c\0\4" + ip4(addr))
        self.udp(server, 53, src, sport, reply)

    def tcp_in(self, server, p):
        gport, port, seq, ack, off, flags, wnd = struct.unpack("!HHIIBBH",
                                                               p[:16])
        data = p[(off >> 4) * 4:]
        key = (server, port, gport)
        self.count_in += 1
        self.segments.append((key, seq, ack, flags, wnd, len(data)))
        if self.drop_in("syn" if flags & SYN else "data" if data else "ack",
                        self.count_in):
            return
        conn = self.conns.get(key)
        if flags & RST:
            if conn:
                conn.sock.close()
                del self.conns[key]
            return
        if flags & SYN:
            if conn:
                return
            target = self.services.get((server, port),
                                       self.services.get(port))
            if target == "silent":
                return
            if target is None:
                self.tcp(key, 0, seq + 1, RST | ACK)
                return
            sock = socket.create_connection(("127.0.0.1", target))
            conn = Conn(self, key, 0x1000, seq, wnd, sock)
            self.conns[key] = conn
            conn.send(SYN | ACK, seq=conn.una)
            return
        if conn is None:
            self.tcp(key, ack, 0, RST)
            return
        conn.input(seq, ack, flags, wnd, data)
