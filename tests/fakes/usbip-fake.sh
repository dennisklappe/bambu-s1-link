#!/bin/sh
# Stand-in for usbip.exe of usbip-win2 in the tests (tests/Home.Tests.ps1). State lives in $S1_FAKE_DIR:
#   calls.txt  every command line          attached  exists while the device is imported
#   port.txt   what "port" prints for it   failonce  the next detach fails and removes this file
# Switches (environment): FAIL=1 attach fails, RACE=1 the device vanishes during detach, STUCK=1 detach always
# fails, PORTFAIL=1 "port" fails. Behaviour follows the usbip-win2 source: detach of a port without a device is an
# error, "attach ... --stop" always succeeds.
D="${S1_FAKE_DIR:?}"
echo "$*" >>"$D/calls.txt"
case "$*" in *--stop) exit 0 ;; esac
case "$1" in
  attach)
    if [ "${FAIL:-}" = 1 ]; then echo "attach failed: no device" >&2; exit 1; fi
    : >"$D/attached"
    echo "successfully attached to port 1"
    exit 0 ;;
  detach)
    if [ ! -e "$D/attached" ]; then echo "usbip: error: device is not connected" >&2; exit 1; fi
    if [ "${RACE:-}" = 1 ]; then rm -f "$D/attached"; echo "usbip: error: device is not connected" >&2; exit 1; fi
    if [ "${STUCK:-}" = 1 ]; then echo "usbip: error: busy" >&2; exit 1; fi
    if [ -e "$D/failonce" ]; then rm -f "$D/failonce"; echo "usbip: error: busy" >&2; exit 1; fi
    rm -f "$D/attached"
    echo "port $3 is successfully detached"
    exit 0 ;;
  port)
    if [ "${PORTFAIL:-}" = 1 ]; then echo "usbip: error: driver not found" >&2; exit 1; fi
    if [ -e "$D/attached" ]; then cat "$D/port.txt"; fi
    exit 0 ;;
esac
exit 2
