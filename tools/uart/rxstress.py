"""Console-RX stress for the 20K: start rx3, announce N bytes, then send the SAME
chunk again and again, answering 'r' (resend) to every checksum, so rx3 never
writes to disk. Reports per round: the board's cs vs ours, and stops on a trap
or silence. Ends rx3 with ^C -- a waiting rx3 would eat the next command.
  PORT= N= ROUNDS= GAP= [DEST=/usr1/kb/stress.tmp] python3 tools/uart/rxstress.py"""
import os, sys, termios, select, time, re
PORT=os.environ["PORT"]; N=int(os.environ.get("N","4000")); ROUNDS=int(os.environ.get("ROUNDS","30"))
GAP=float(os.environ.get("GAP","0.0006"))
fd=os.open(PORT, os.O_RDWR|os.O_NOCTTY)
a=termios.tcgetattr(fd); a[0]=termios.IGNBRK; a[1]=0; a[2]=termios.CLOCAL|termios.CREAD|termios.CS8; a[3]=0
a[4]=a[5]=termios.B57600; a[6][termios.VMIN]=0; a[6][termios.VTIME]=0; termios.tcsetattr(fd, termios.TCSANOW, a)
buf=bytearray()
def rd(t=0.2):
    if select.select([fd],[],[],t)[0]: buf.extend(os.read(fd,65536))
def wait_re(p,tmo,start):
    rx=re.compile(p); e=time.time()+tmo
    while time.time()<e:
        m=rx.search(bytes(buf[start:]).decode("latin1"))
        if m: return m
        rd()
    return None
def slow(b):
    for x in b: os.write(fd,bytes([x])); time.sleep(0.02)
def blast(b):
    off=0
    while off<len(b): os.write(fd,b[off:off+32]); off+=32; time.sleep(32*GAP)
chunk=bytes((b"0123456789abcdef"*((N//16)+1))[:N]); want=sum(chunk)%65521
rd(0.5); os.write(fd,b"\r"); rd(1.0); buf.clear()
slow(("/usr1/c/rx3 " + os.environ.get("DEST","/usr1/kb/stress.tmp") + "\r").encode())
if not wait_re(r"rx3: ready",10,0): print("no ready"); print(repr(bytes(buf[-300:]))); sys.exit(1)
time.sleep(0.3); slow(str(N).encode()+b"\n"); mark=len(buf)
ok=bad=0
for r in range(ROUNDS):
    if not wait_re(r"go",30,mark): print("round %d: no go"%r); break
    mark=len(buf); time.sleep(0.25); blast(chunk)
    m=wait_re(r"cs (-?\d+)\r?\n|TRAP[^\r\n]*",30,mark)
    if not m: print("round %d: SILENT after the chunk"%r); break
    if "TRAP" in m.group(0): print("round %d: %s"%(r,m.group(0))); break
    cs=int(m.group(1)); mark=len(buf)
    if cs==want: ok+=1
    else: bad+=1; print("round %d: cs %d (want %d)"%(r,cs,want))
    os.write(fd,b"r")
time.sleep(0.5); os.write(fd,b""); rd(1.0)   # END rx3: it would eat the next command
print("rounds ok %d, bad cs %d"%(ok,bad)); print("after break:", "BREAK" in bytes(buf).decode("latin1"))
os.close(fd)
