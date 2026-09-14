#!/usr/bin/env python3
"""Self-test of slippeer.py's user-space TCP: a scripted SLIP client (the
Kronos's role) connects through the peer to a local echo server, sends a line,
expects it back, closes. No emulator, no root.

    python3 test_slippeer_tcp.py          -> prints PASS or the failing step
"""
import os, pty, socket, struct, subprocess, sys, threading, time, tty
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import slippeer as sp

def echo_server(srv):
    c, _ = srv.accept()
    data = c.recv(4096)
    c.sendall(b"echo:" + data)
    time.sleep(0.3)
    c.close()

def main():
    srv = socket.socket(); srv.bind(("127.0.0.1", 0)); srv.listen(1)
    port = srv.getsockname()[1]
    threading.Thread(target=echo_server, args=(srv,), daemon=True).start()
    m, s = pty.openpty(); tty.setraw(m); tty.setraw(s)
    slave = os.ttyname(s)
    proc = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(__file__), "slippeer.py"), slave],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(0.5)
    dec = sp.SlipDecoder(); me = "192.168.240.2"; dst = "127.0.0.1"; sport = 30000
    iss = 1000; snd = iss; rcv = 0
    def send(flags, payload=b"", seq=None):
        os.write(m, sp.slip_encode(sp.tcp_segment(me, sport, dst, port, snd if seq is None else seq, rcv, flags, 4096, payload)))
    def recv(timeout=3.0):
        end = time.time() + timeout
        while time.time() < end:
            import select
            r, _, _ = select.select([m], [], [], 0.2)
            if not r: continue
            for pkt in dec.feed(os.read(m, 65536)):
                if pkt[9] != 6: continue
                ihl = (pkt[0] & 15) * 4; t = pkt[ihl:]
                sp_, dp, seq, ack, offfl, flags, win, cks, urg = struct.unpack("!HHIIBBHHH", t[:20])
                pseudo = pkt[12:20] + bytes([0, 6]) + struct.pack("!H", len(t))
                assert sp.csum(pseudo + t) == 0, "peer sent a bad TCP checksum"
                return flags, seq, ack, t[(offfl >> 4) * 4:]
        raise AssertionError("no segment from the peer")
    try:
        send(sp.SYN); snd += 1
        f, seq, ack, data = recv(); assert f & sp.SYN and f & sp.ACK and ack == snd, "no SYN-ACK: flags %s ack %d" % (sp.flagstr(f), ack)
        rcv = (seq + 1) & 0xFFFFFFFF
        send(sp.ACK)
        msg = b"hello kronos\r\n"
        send(sp.ACK | sp.PSH, msg)
        got = b""; acked = False
        for _ in range(4):
            f, seq, ack, data = recv()
            if ack == snd + len(msg): acked = True
            if data:
                assert seq == rcv, "data seq %d expected %d" % (seq, rcv)
                got += data; rcv = (rcv + len(data)) & 0xFFFFFFFF; send(sp.ACK)
            if got.endswith(msg): break
        assert acked, "our data was never acked"
        assert got == b"echo:" + msg, "echo mismatch: %r" % got
        snd += len(msg)
        f, seq, ack, data = recv(); assert f & sp.FIN and seq == rcv, "expected FIN from the peer, got %s" % sp.flagstr(f)
        rcv = (rcv + 1) & 0xFFFFFFFF; send(sp.ACK)
        send(sp.FIN | sp.ACK); f, seq, ack, data = recv(); assert f & sp.ACK and ack == snd + 1, "our FIN not acked"
        print("PASS: SYN/SYN-ACK/ACK, %d bytes echoed, FIN both ways, checksums good" % len(got))
    except AssertionError as e:
        print("FAIL:", e)
        proc.terminate(); print(proc.communicate(timeout=2)[0][-2000:]); sys.exit(1)
    finally:
        proc.terminate()
        try: print(proc.communicate(timeout=2)[0][-1500:])
        except Exception: pass

if __name__ == "__main__":
    main()
