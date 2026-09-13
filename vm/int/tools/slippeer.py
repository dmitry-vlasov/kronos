#!/usr/bin/env python3
"""slippeer.py -- a user-space SLIP peer for the emulator's pty line.

    python3 slippeer.py /dev/pts/N [--me 192.168.240.1] [--kronos 192.168.240.2] [-v]

Plays the ESP's role without root: reads SLIP frames from the pty the VM
announces (`slip-pty: /dev/pts/N` on stderr with KRONOS_SLIP_PTY=1),
answers ICMP echo requests itself, and forwards UDP datagrams to their real
destination through an ordinary socket, returning the reply as an IP/UDP
datagram from that destination.  That is enough for the IP binding test
(the Kronos answers our pings; we answer its) and for one-shot UDP
requests such as NTP or DNS.  TCP is not forwarded (a user-space peer
would have to speak TCP itself; use slattach as root for that).

Every frame is logged one line per packet; -v dumps the bytes.
"""
import os, select, socket, struct, sys, time

END, ESC, ESC_END, ESC_ESC = 0xC0, 0xDB, 0xDC, 0xDD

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
    dec = SlipDecoder(); ident = 1
    pending = {}          # udp socket -> (kronos_src_ip, kronos_sport, dst_ip, dport, deadline)
    log = lambda s: (print(time.strftime("%H:%M:%S"), s), sys.stdout.flush())
    log("slippeer: %s, me %s, kronos %s" % (pty, me, kronos))
    def send(pkt):
        os.write(fd, slip_encode(pkt))
    while True:
        socks = list(pending)
        r, _, _ = select.select([fd] + socks, [], [], 1.0)
        now = time.time()
        for s in socks:
            if s in r:
                data, (rip, rport) = s.recvfrom(65535)
                ksrc, ksport, dip, dport, _ = pending.pop(s); s.close()
                log("udp  %s:%d -> kronos:%d  %d bytes (reply)" % (rip, rport, ksport, len(data)))
                send(udp_packet(rip, rport, ksrc, ksport, data))
            elif pending[s][4] < now:
                log("udp  no reply from %s:%d within timeout" % (pending[s][2], pending[s][3]))
                pending.pop(s); s.close()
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
                send(ip_packet(dst, src, 1, reply, ident)); ident += 1
            elif proto == 1 and len(payload) >= 8 and payload[0] == 0:
                log("icmp echo REPLY %s -> %s (id %s)" % (src, dst, payload[4:6].hex()))
            elif proto == 17 and len(payload) >= 8:
                sport, dport, ulen, ucks = struct.unpack("!HHHH", payload[:8])
                udata = payload[8:ulen]
                # verify the sender's UDP checksum (pseudo-header + udp)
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
            else:
                log("proto %d %s -> %s, %d bytes: ignored" % (proto, src, dst, len(payload)))

if __name__ == "__main__":
    main()
