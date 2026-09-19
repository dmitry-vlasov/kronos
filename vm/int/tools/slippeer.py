#!/usr/bin/env python3
"""slippeer.py -- a user-space SLIP peer for the emulator's pty line.

    python3 slippeer.py /dev/pts/N [--me 192.168.240.1] [--kronos 192.168.240.2] [-v]

Plays the ESP's role without root: reads SLIP frames from the pty the VM
announces (`slip-pty: /dev/pts/N` on stderr with KRONOS_SLIP_PTY=1),
answers ICMP echo requests itself, forwards UDP datagrams to their real
destination through an ordinary socket, returning the reply as an IP/UDP
datagram from that destination, and -- since 2026-09-14 -- TERMINATES TCP
itself: a SYN from the Kronos opens a real TCP socket to the destination,
the peer answers SYN-ACK, ACKs every in-order byte and copies it into the
socket, and sends what the socket returns as segments (one in flight,
retransmitted after a second, honouring the Kronos window), FIN both ways.
No root, no slattach; the Linux stack is not involved on the SLIP side, so
what the Kronos sees is exactly what this file does -- and every header
it sends is checked (IP and TCP checksums) and logged.

Every frame is logged one line per packet; -v dumps the bytes.
"""
import os, random, select, socket, struct, sys, time

END, ESC, ESC_END, ESC_ESC = 0xC0, 0xDB, 0xDC, 0xDD
FIN, SYN, RST, PSH, ACK, URG = 1, 2, 4, 8, 16, 32
MSS = 536                       # what we advertise and never exceed: the Kronos MTU is 576
DROP_FIN = os.environ.get("SLIPPEER_DROP_FIN", "") not in ("", "0")
RST_ON_DATA = os.environ.get("SLIPPEER_RST_ON_DATA", "") not in ("", "0")
# ^ test aid (default OFF): the instant the Kronos sends application data
# (its GET), reply RST instead of ACK -- models a server/NAT that resets an
# ESTABLISHED connection after the request, the board's real reset case.
# ^ test aid (default OFF): silently drop a pure FIN from the Kronos, modelling
# the board's lossy link where the close handshake never completes, so a
# graceful close leaves the session (and its queued receive) lingering.
RTO = 1.0                       # stop-and-wait retransmit timer, seconds
MAXTRIES = 8

def slip_encode(pkt):
    out = bytearray([END])
    for b in pkt:
        if b == END: out += bytes([ESC, ESC_END])
        elif b == ESC: out += bytes([ESC, ESC_ESC])
        else: out.append(b)
    out.append(END)
    return bytes(out)

class SlipDecoder:
    def __init__(self): self.buf = bytearray(); self.esc = False
    def feed(self, data):
        frames = []
        for b in data:
            if self.esc:
                self.buf.append(END if b == ESC_END else ESC if b == ESC_ESC else b); self.esc = False
            elif b == END:
                if self.buf: frames.append(bytes(self.buf)); self.buf = bytearray()
            elif b == ESC: self.esc = True
            else: self.buf.append(b)
        return frames

def csum(data):
    if len(data) % 2: data += b"\0"
    s = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while s >> 16: s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF

def ip_packet(src, dst, proto, payload, ident=0):
    hdr = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(payload), ident, 0, 64, proto, 0,
                      socket.inet_aton(src), socket.inet_aton(dst))
    hdr = hdr[:10] + struct.pack("!H", csum(hdr)) + hdr[12:]
    return hdr + payload

def udp_packet(src, sport, dst, dport, payload):
    return ip_packet(src, dst, 17, struct.pack("!HHHH", sport, dport, 8 + len(payload), 0) + payload)

def tcp_segment(src, sport, dst, dport, seq, ack, flags, win, payload=b"", opts=b""):
    off = (20 + len(opts)) // 4
    hdr = struct.pack("!HHIIBBHHH", sport, dport, seq & 0xFFFFFFFF, ack & 0xFFFFFFFF,
                      off << 4, flags, win, 0, 0) + opts
    pseudo = socket.inet_aton(src) + socket.inet_aton(dst) + struct.pack("!BBH", 0, 6, len(hdr) + len(payload))
    c = csum(pseudo + hdr + payload)
    hdr = hdr[:16] + struct.pack("!H", c) + hdr[18:]
    return ip_packet(src, dst, 6, hdr + payload)

def flagstr(f):
    return "".join(n for b, n in ((SYN, "S"), (ACK, "A"), (FIN, "F"), (RST, "R"), (PSH, "P"), (URG, "U")) if f & b) or "-"

class TcpConn:
    """One TCP connection terminated here and bridged to a real socket."""
    def __init__(self, peer, ksrc, ksport, dst, dport, irs):
        self.peer = peer; self.ksrc = ksrc; self.ksport = ksport; self.dst = dst; self.dport = dport
        self.irs = irs; self.rcv_nxt = (irs + 1) & 0xFFFFFFFF
        self.iss = random.randrange(1 << 32); self.snd_nxt = (self.iss + 1) & 0xFFFFFFFF
        self.snd_una = self.iss; self.kwin = 0; self.kmss = MSS
        self.state = "SYN_RCVD"; self.sock = None; self.outq = bytearray()
        self.inflight = None; self.sent_at = 0; self.tries = 0; self.fin_wanted = False; self.fin_sent = False
        self.peer_fin = False; self.sock_eof = False; self.log = peer.log
    def key(self): return (self.ksrc, self.ksport, self.dst, self.dport)
    def send(self, flags, payload=b"", opts=b""):
        self.peer.send(tcp_segment(self.dst, self.dport, self.ksrc, self.ksport,
                                   self.snd_nxt if not (flags & SYN) else self.iss,
                                   self.rcv_nxt, flags, 8192, payload, opts))
    def connect(self):
        try:
            self.sock = socket.create_connection((self.dst, self.dport), timeout=5.0)
            self.sock.setblocking(False)
        except OSError as e:
            self.log("tcp  %s:%d -> %s:%d connect failed: %s -> RST" % (self.ksrc, self.ksport, self.dst, self.dport, e))
            self.peer.send(tcp_segment(self.dst, self.dport, self.ksrc, self.ksport, 0, self.rcv_nxt, RST | ACK, 0))
            return False
        self.send(SYN | ACK, opts=struct.pack("!BBH", 2, 4, MSS))
        self.log("tcp  %s:%d -> %s:%d: connected, SYN-ACK sent (iss %d, mss %d)" % (self.ksrc, self.ksport, self.dst, self.dport, self.iss, MSS))
        return True
    def segment_in(self, seq, ack, flags, win, payload):
        self.kwin = win
        if DROP_FIN and (flags & FIN) and not payload:
            self.log("tcp  DROPPING kronos FIN (lossy-close test)"); return
        if flags & RST:
            self.log("tcp  RST from kronos: closing %s:%d" % (self.dst, self.dport)); self.close(); return
        if self.state == "SYN_RCVD":
            if flags & ACK and ack == self.snd_nxt:
                self.state = "ESTABLISHED"; self.snd_una = ack
                self.log("tcp  ESTABLISHED %s:%d <-> %s:%d" % (self.ksrc, self.ksport, self.dst, self.dport))
            elif flags & SYN:
                self.send(SYN | ACK, opts=struct.pack("!BBH", 2, 4, MSS)); return   # SYN retransmitted
            else:
                return
        # acknowledgements of our data
        if flags & ACK and self.inflight is not None:
            end = (self.snd_una + len(self.inflight[1]) + (1 if self.inflight[0] & FIN else 0)) & 0xFFFFFFFF
            if ack == end:
                self.snd_una = end; self.inflight = None; self.tries = 0
                if self.fin_sent and self.snd_una == self.snd_nxt:
                    self.log("tcp  our FIN acked");
                    if self.peer_fin: self.close()
        # in-order data / FIN from the Kronos
        if seq == self.rcv_nxt:
            if payload and RST_ON_DATA:
                self.log("tcp  RST_ON_DATA: resetting after %d bytes from kronos" % len(payload))
                self.peer.send(tcp_segment(self.dst, self.dport, self.ksrc, self.ksport,
                                           self.snd_nxt, 0, RST, 0)); self.close(); return
            if payload:
                self.rcv_nxt = (self.rcv_nxt + len(payload)) & 0xFFFFFFFF
                try: self.sock.sendall(payload)
                except OSError as e: self.log("tcp  socket send failed: %s" % e); self.close(); return
                self.log("tcp  kronos -> %s:%d %d bytes, acked" % (self.dst, self.dport, len(payload)))
                self.send(ACK)
            if flags & FIN:
                self.rcv_nxt = (self.rcv_nxt + 1) & 0xFFFFFFFF; self.peer_fin = True
                self.log("tcp  FIN from kronos, acked; closing the socket's write side")
                self.send(ACK)
                try: self.sock.shutdown(socket.SHUT_WR)
                except OSError: pass
                if self.fin_sent and self.inflight is None: self.close()
        elif payload or flags & FIN:
            self.log("tcp  out-of-order seq %d (expected %d): re-ACK" % (seq, self.rcv_nxt)); self.send(ACK)
        self.pump()
    def socket_readable(self):
        try: data = self.sock.recv(65536)
        except BlockingIOError: return
        except OSError as e: self.log("tcp  socket recv failed: %s" % e); data = b""
        if data:
            self.outq += data
        elif not self.sock_eof:
            self.fin_wanted = True; self.sock_eof = True
            self.log("tcp  %s:%d closed: FIN to kronos after %d queued bytes" % (self.dst, self.dport, len(self.outq)))
        self.pump()
    def pump(self):
        """One segment in flight at a time; respect the Kronos window."""
        if self.inflight is not None or self.state != "ESTABLISHED": return
        if self.outq:
            n = min(len(self.outq), self.kmss, self.kwin if self.kwin > 0 else 0)
            if n <= 0: return          # zero window: wait for an update
            chunk = bytes(self.outq[:n]); del self.outq[:n]
            flags = ACK | PSH
            self.inflight = (flags, chunk); self.sent_at = time.time(); self.tries = 1
            self.send(flags, chunk); self.snd_nxt = (self.snd_nxt + n) & 0xFFFFFFFF
            self.log("tcp  %s:%d -> kronos %d bytes seq %d" % (self.dst, self.dport, n, (self.snd_nxt - n) & 0xFFFFFFFF))
        elif self.fin_wanted and not self.fin_sent:
            self.inflight = (FIN | ACK, b""); self.sent_at = time.time(); self.tries = 1
            self.send(FIN | ACK); self.snd_nxt = (self.snd_nxt + 1) & 0xFFFFFFFF; self.fin_sent = True
    def tick(self, now):
        if self.inflight is not None and now - self.sent_at > RTO:
            if self.tries >= MAXTRIES:
                self.log("tcp  giving up on %s:%d after %d retransmits" % (self.dst, self.dport, self.tries)); self.close(); return
            flags, chunk = self.inflight; self.tries += 1; self.sent_at = now
            save = self.snd_nxt; self.snd_nxt = self.snd_una; self.send(flags, chunk); self.snd_nxt = save
            self.log("tcp  retransmit #%d to kronos (%d bytes, seq %d)" % (self.tries, len(chunk), self.snd_una))
    def close(self):
        if self.sock:
            try: self.sock.close()
            except OSError: pass
        self.sock = None; self.state = "CLOSED"
        self.peer.conns.pop(self.key(), None)

class Peer:
    def __init__(self, fd, me, kronos, verbose):
        self.fd = fd; self.me = me; self.kronos = kronos; self.verbose = verbose
        self.conns = {}; self.ident = 1
    def log(self, s): print(time.strftime("%H:%M:%S"), s); sys.stdout.flush()
    def send(self, pkt):
        if self.verbose: self.log("  out " + pkt.hex())
        os.write(self.fd, slip_encode(pkt))

def main():
    args = sys.argv[1:]
    if not args: sys.exit(__doc__)
    pty = args[0]; me = "192.168.240.1"; kronos = "192.168.240.2"; verbose = False
    i = 1
    while i < len(args):
        if args[i] == "--me": me = args[i + 1]; i += 2
        elif args[i] == "--kronos": kronos = args[i + 1]; i += 2
        elif args[i] == "-v": verbose = True; i += 1
        else: sys.exit("unknown option " + args[i])
    fd = os.open(pty, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        import termios, tty
        tty.setraw(fd)
    except Exception:
        pass
    peer = Peer(fd, me, kronos, verbose); log = peer.log
    dec = SlipDecoder()
    pending = {}          # udp socket -> (kronos_src_ip, kronos_sport, dst_ip, dport, deadline)
    log("slippeer: %s, me %s, kronos %s (ICMP, UDP forward, TCP terminate)" % (pty, me, kronos))
    while True:
        socks = list(pending)
        tsocks = {c.sock: c for c in list(peer.conns.values()) if c.sock is not None and not c.sock_eof}
        r, _, _ = select.select([fd] + socks + list(tsocks), [], [], 0.2)
        now = time.time()
        for c in list(peer.conns.values()): c.tick(now)
        for s in socks:
            if s in r:
                data, (rip, rport) = s.recvfrom(65535)
                ksrc, ksport, dip, dport, _ = pending.pop(s); s.close()
                log("udp  %s:%d -> kronos:%d  %d bytes (reply)" % (rip, rport, ksport, len(data)))
                peer.send(udp_packet(rip, rport, ksrc, ksport, data))
            elif pending[s][4] < now:
                log("udp  no reply from %s:%d within timeout" % (pending[s][2], pending[s][3]))
                pending.pop(s); s.close()
        for s, c in tsocks.items():
            if s in r: c.socket_readable()
        if fd not in r: continue
        try: data = os.read(fd, 65536)
        except BlockingIOError: continue
        if not data: break
        for pkt in dec.feed(data):
            if len(pkt) < 20 or pkt[0] >> 4 != 4:
                log("not IPv4: %d bytes %s" % (len(pkt), pkt[:8].hex())); continue
            ihl = (pkt[0] & 15) * 4; total = struct.unpack("!H", pkt[2:4])[0]
            proto = pkt[9]; src = socket.inet_ntoa(pkt[12:16]); dst = socket.inet_ntoa(pkt[16:20])
            if csum(pkt[:ihl]) != 0:
                log("BAD IP CHECKSUM from %s (computed over header != 0)" % src)
            payload = pkt[ihl:total]
            if verbose: log("  raw " + pkt.hex())
            if proto == 1 and len(payload) >= 8 and payload[0] == 8:
                log("icmp echo request %s -> %s, %d bytes: replying" % (src, dst, len(payload)))
                reply = bytes([0, 0]) + b"\0\0" + payload[4:]
                reply = reply[:2] + struct.pack("!H", csum(reply)) + reply[4:]
                peer.send(ip_packet(dst, src, 1, reply, peer.ident)); peer.ident += 1
            elif proto == 1 and len(payload) >= 8 and payload[0] == 0:
                log("icmp echo REPLY %s -> %s (id %s)" % (src, dst, payload[4:6].hex()))
            elif proto == 17 and len(payload) >= 8:
                sport, dport, ulen, ucks = struct.unpack("!HHHH", payload[:8])
                udata = payload[8:ulen]
                if ucks != 0:
                    pseudo = pkt[12:20] + bytes([0, 17]) + struct.pack("!H", ulen)
                    if csum(pseudo + payload[:ulen]) != 0:
                        log("udp  BAD UDP CHECKSUM from kronos (would be dropped by a real server)")
                    else:
                        log("udp  checksum OK")
                log("udp  kronos:%d -> %s:%d  %d bytes: forwarding" % (sport, dst, dport, len(udata)))
                s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                try:
                    s.sendto(udata, (dst, dport))
                    pending[s] = (src, sport, dst, dport, now + 5.0)
                except OSError as e:
                    log("udp  sendto %s:%d failed: %s" % (dst, dport, e)); s.close()
            elif proto == 6 and len(payload) >= 20:
                sport, dport, seq, ack, offfl, flags, win, tcks, urg = struct.unpack("!HHIIBBHHH", payload[:20])
                hlen = (offfl >> 4) * 4
                pseudo = pkt[12:20] + bytes([0, 6]) + struct.pack("!H", len(payload))
                ok = csum(pseudo + payload) == 0
                tdata = payload[hlen:]
                log("tcp  kronos:%d -> %s:%d %s seq %d ack %d win %d len %d hlen %d %s" %
                    (sport, dst, dport, flagstr(flags), seq, ack, win, len(tdata), hlen,
                     "checksum OK" if ok else "BAD TCP CHECKSUM (a real host drops this)"))
                if not ok: continue
                key = (src, sport, dst, dport); c = peer.conns.get(key)
                if c is None:
                    if flags & SYN and not flags & ACK:
                        c = TcpConn(peer, src, sport, dst, dport, seq)
                        if c.connect(): peer.conns[key] = c
                    elif not flags & RST:
                        log("tcp  no such connection: RST")
                        peer.send(tcp_segment(dst, dport, src, sport, ack if flags & ACK else 0,
                                              (seq + len(tdata) + (1 if flags & (SYN | FIN) else 0)) & 0xFFFFFFFF,
                                              RST | ACK, 0))
                else:
                    c.segment_in(seq, ack, flags, win, tdata)
            else:
                log("proto %d %s -> %s, %d bytes: ignored" % (proto, src, dst, len(payload)))

if __name__ == "__main__":
    main()
