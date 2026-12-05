#!/usr/bin/env bash
# Bring the SLIP link to the ESP up or down, exclusively.
#
# slattach holds the tty under SLIP line discipline, so esptool and esptest.py
# cannot open it at the same time -- they fail in termios with a traceback that
# looks like a hardware fault. Always "down" before using a raw serial tool.
#
#   bash slip.sh up      | down | status
set -u
PORT=${PORT:-/dev/serial/by-id/usb-Silicon_Labs_CP2102_USB_to_UART_Bridge_Controller_0001-if00-port0}

case "${1:-status}" in
  down)
    sudo pkill slattach 2>/dev/null
    sleep 0.5
    sudo ip link del sl0 2>/dev/null
    echo "slip down; port free for esptool / esptest.py"
    ;;
  up)
    sudo -v
    # Tear down FULLY before rebuilding. Starting slattach while the previous
    # one is still releasing the tty gives "tty_set_disc: Input/output error"
    # and leaves an sl0 that exists but is not attached to the port -- packets
    # go nowhere and it looks exactly like a hardware fault.
    sudo pkill slattach 2>/dev/null
    for i in 1 2 3 4 5 6 7 8 9 10; do
        pgrep slattach >/dev/null || break
        sleep 0.3
    done
    if pgrep slattach >/dev/null; then
        echo "slattach will not die; kill it by hand" >&2; exit 1
    fi
    sudo ip link del sl0 2>/dev/null
    sleep 0.5
    sudo slattach -L -p slip -s 115200 "$PORT" &
    sleep 1.5
    if ! ip link show sl0 >/dev/null 2>&1; then
        echo "slattach did not create sl0 -- is something else holding the port?" >&2
        exit 1
    fi
    sudo ip addr add 192.168.240.2 peer 192.168.240.1 dev sl0
    sudo ip link set sl0 mtu 1500 up
    echo "slip up on $(readlink -f "$PORT")"
    ip -s link show sl0
    ;;
  *)
    echo "port     : $PORT -> $(readlink -f "$PORT" 2>/dev/null || echo MISSING)"
    echo -n "slattach : "; pgrep -a slattach || echo "(not running)"
    echo -n "sl0      : "; ip -br link show sl0 2>/dev/null || echo "(absent)"
    ;;
esac
