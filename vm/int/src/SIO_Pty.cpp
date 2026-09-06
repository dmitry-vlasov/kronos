#include "preCompiled.h"
#include "SIO_Pty.h"

#include <cstdio>
#include <cstring>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <pty.h>

ptyOut::ptyOut() : fd(-1) {}

ptyOut::~ptyOut()
{
    if (fd >= 0) close(fd);
}

// Open a pty and NAME IT ON STDERR, because the slave path is what the host
// side has to attach to and it is allocated, not fixed.
bool ptyOut::open(const char *label)
{
    int slave = -1;
    char name[256];

    if (openpty(&fd, &slave, name, NULL, NULL) != 0)
    {
        fprintf(stderr, "%s: openpty failed\n", label);
        return false;
    }

    struct termios t;
    if (tcgetattr(fd, &t) == 0) { cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t); }
    if (tcgetattr(slave, &t) == 0) { cfmakeraw(&t); tcsetattr(slave, TCSANOW, &t); }

    // The slave stays open so the pty does not collapse between host attaches.
    fcntl(fd, F_SETFL, O_NONBLOCK);
    fprintf(stderr, "%s: %s\n", label, name);
    fflush(stderr);
    return true;
}

// Non-blocking: EMPTY when there is nothing, which is what cI polls for.
int ptyOut::busyRead()
{
    if (fd < 0) return EMPTY;
    unsigned char ch;
    ssize_t n = ::read(fd, &ch, 1);
    return n == 1 ? (int)ch : EMPTY;
}

void ptyOut::write(char *ptr, int bytes)
{
    if (fd >= 0 && bytes > 0) { ssize_t r = ::write(fd, ptr, bytes); (void)r; }
}

void ptyOut::writeChar(char ch)
{
    write(&ch, 1);
}


SioPty::SioPty(int a, int ip) : o(), i(a, ip, &o) {}
SioPty::~SioPty() {}

int  SioPty::addr()   { return i.addr(); }
int  SioPty::ipt()    { return i.ipt(); }
int  SioPty::inpIpt() { return i.inpIpt(); }
int  SioPty::outIpt() { return i.outIpt(); }
int  SioPty::inp(int a) { return i.inp(a); }
void SioPty::out(int a, int d) { i.out(a, d); }

int  SioPty::busyRead() { return o.busyRead(); }
void SioPty::write(char *p, int n) { o.write(p, n); }
void SioPty::writeChar(char c) { o.writeChar(c); }
