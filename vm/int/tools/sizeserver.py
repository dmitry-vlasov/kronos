#!/usr/bin/env python3
"""sizeserver.py PORT N1 N2 ... -- on each connection send a greeting of N_k
bytes (cycling through the list), one segment if the stack allows, then wait
up to 8 s for a line and close.  Finds the size at which a NAT or link drops
TCP data: `tget a=.. p=PORT` prints what arrived."""
import socket, sys, time
port = int(sys.argv[1]); sizes = [int(x) for x in sys.argv[2:]] or [40, 120, 250, 400, 600]
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", port)); srv.listen(2); i = 0
print("sizeserver on", port, "sizes", sizes, flush=True)
while True:
    c, a = srv.accept(); n = sizes[i % len(sizes)]; i += 1
    body = ("%d-byte greeting: " % n).encode(); body += b"x" * max(0, n - len(body) - 2) + b"\r\n"
    c.settimeout(8.0)
    try:
        c.sendall(body); print("sent", len(body), "to", a, flush=True)
        try: d = c.recv(200); print("got", d[:60], flush=True)
        except socket.timeout: print("no line from client", flush=True)
    except OSError as e: print("error", e, flush=True)
    c.close()
