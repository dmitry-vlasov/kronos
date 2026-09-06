#pragma once

#include "SIO.h"

// A serial line backed by a host PTY, so the Linux side can attach anything
// that speaks to a tty -- slattach for SLIP, or a plain terminal.
//
// It exists because the TCP-backed SioTcp lines DO NOT WORK ON LINUX:
// cO_lin_tcp.cpp is the Windows implementation with its body commented out, so
// nothing ever listens on port 8086 and connecting is refused. Without a
// working second line there is no way to develop a link driver (NETslip)
// against the VM, and the only loop left is push-to-the-board.
//
// The Kronos half is the stock cI, so the register semantics are exactly the
// console's (0200 = char available, 0100 = interrupt enable) and match the
// FPGA's dl11_console. Only the host half is new.

class ptyOut : public SIOOutbound
{
public:
    ptyOut();
    virtual ~ptyOut();
    bool open(const char *label);

    virtual int  busyRead();
    virtual void write(char *ptr, int bytes);
    virtual void writeChar(char ch);
    virtual void onKey(bool, int, int, int) {}

private:
    int fd;
};


class SioPty : public SIO
{
public:
    SioPty(int addr, int ipt);
    virtual ~SioPty();

    bool open(const char *label) { return o.open(label); }

    virtual int  addr();
    virtual int  ipt();
    virtual int  inpIpt();
    virtual int  outIpt();
    virtual int  inp(int addr);
    virtual void out(int addr, int data);

    virtual int  busyRead();
    virtual void write(char *ptr, int bytes);
    virtual void writeChar(char ch);
    virtual void onKey(bool, int, int, int) {}

private:
    ptyOut o;
    cI     i;
};
