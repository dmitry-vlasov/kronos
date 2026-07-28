#!/usr/bin/env python3
"""Exercise console.py's INTERACTIVE path without a board or a human.

This exists because the interactive branch shipped twice with a fault that a
syntax check and a --capture run could never catch: `--capture` and `--decode`
never take the keyboard, so the keystroke handling -- including the Ctrl-C
escape hatch -- was literally never executed until a user pressed a key. It
crashed on the first one.

The trick is to give console.py a PTY as stdin (so `sys.stdin.isatty()` is true
and it enters interactive mode) and a second PTY as the "serial port", then
type into it and watch what comes out the other side.

    ./test_console.py
"""
import os
import pty
import select
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CONSOLE = os.path.join(HERE, 'console.py')


def run_case(name, keys, expect_exit, board_says=b''):
    # PTY 1: stands in for the serial port. PTY 2: stands in for the keyboard.
    port_master, port_slave = pty.openpty()
    key_master, key_slave = pty.openpty()
    port_name = os.ttyname(port_slave)

    p = subprocess.Popen(
        [sys.executable, CONSOLE, '--port', port_name, '--baud', '57600',
         '--log', '/tmp/test_console.log'],
        stdin=key_slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        close_fds=True)
    os.close(key_slave)
    os.close(port_slave)

    time.sleep(1.0)                       # let it attach and print its banner
    if board_says:
        os.write(port_master, board_says)
        time.sleep(0.3)
    for k in keys:
        os.write(key_master, k)
        time.sleep(0.15)

    try:
        out = p.communicate(timeout=8)[0].decode('latin1')
        timed_out = False
    except subprocess.TimeoutExpired:
        p.kill()
        out = p.communicate()[0].decode('latin1')
        timed_out = True

    os.close(port_master)
    os.close(key_master)

    crashed = 'Traceback' in out
    exited = not timed_out
    ok = (not crashed) and (exited == expect_exit)
    print('%-42s %s' % (name, 'PASS' if ok else 'FAIL'))
    if crashed:
        print('    CRASHED:')
        for ln in out.splitlines():
            if 'Error' in ln or 'File "' in ln:
                print('      ' + ln.strip())
    elif exited != expect_exit:
        print('    expected exit=%s, got exit=%s' % (expect_exit, exited))
    return ok


def main():
    print('exercising console.py interactive mode against a pseudo-board\n')
    ok = True
    # Ordinary typing must NOT crash and must NOT exit -- this is the case that
    # was broken: the first keystroke hit an uninitialised variable.
    ok &= run_case('typing a character stays attached', [b's'], False,
                   board_says=b'username: ')
    ok &= run_case('typing a word stays attached', [b'g', b'u', b'e', b's'],
                   False)
    # A single Ctrl-C goes to the board, it does not quit.
    ok &= run_case('single Ctrl-C does not quit', [b'\x03'], False)
    # Three fast Ctrl-C presses detach.
    ok &= run_case('three fast Ctrl-C quit', [b'\x03', b'\x03', b'\x03'], True)
    # The proper escape.
    ok &= run_case('Ctrl-] quits', [b'\x1d'], True)
    # Backspace must be translated to ^H for the OS, and not crash.
    ok &= run_case('Backspace (DEL) is handled', [b'a', b'\x7f'], False)
    print('\n%s' % ('all cases passed' if ok else 'FAILURES ABOVE'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
