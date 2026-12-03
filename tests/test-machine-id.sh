#!/bin/sh
# Tests for the machine ID the init derives from the board's serial number
# (functions.sh: board_serial, machine_id_for, set_machine_id). Runs anywhere:
# sysfs and the root filesystem are faked.
#
#   sh tests/test-machine-id.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0

check() {					# check <what> <expected> <got>
	if [ "$2" = "$3" ]; then
		echo "  ok    $1: $3"
	else
		echo "  FAIL  $1: expected '$2', got '$3'"
		fail=1
	fi
}

SYSFS="$T/sys"
SYSROOT="$T/root"
. "$HERE/../initramfs/usr/share/citronics-initramfs/functions.sh"
echo_kmsg() { :; }

reset() {
	rm -rf "$T/sys" "$T/root"
	mkdir -p "$T/sys/devices/soc0" "$T/sys/firmware/devicetree/base" "$T/root/etc" "$T/root/var/lib/dbus"
}
socinfo() { printf '%s\n' "$1" > "$T/sys/devices/soc0/serial_number"; }
dt_serial() { printf '%s\000' "$1" > "$T/sys/firmware/devicetree/base/serial-number"; }

echo "serial number"
reset; socinfo 1234567890; dt_serial a6fb4b26
check "SoC serial first" 1234567890 "$(board_serial)"
reset; dt_serial a6fb4b26
check "device tree without SoC serial" a6fb4b26 "$(board_serial)"
reset; socinfo 0; dt_serial a6fb4b26
check "SoC serial 0 ignored" a6fb4b26 "$(board_serial)"
reset
board_serial >/dev/null && r=found || r=none
check "none" none "$r"

echo "machine ID"
id=$(machine_id_for a6fb4b26)
check "same serial, same ID" "$id" "$(machine_id_for a6fb4b26)"
[ "$id" != "$(machine_id_for a6fb4b27)" ] && r=differ || r=same
check "other serial, other ID" differ "$r"
echo "$id" | grep -qE '^[0-9a-f]{12}4[0-9a-f]{3}[89ab][0-9a-f]{15}$' && r=yes || r=no
check "32 hex digits, UUID v4 layout ($id)" yes "$r"

echo "written to the root"
reset; dt_serial a6fb4b26
echo 0483e0aa8dfb4acfaf269311476ef763 > "$T/root/etc/machine-id"
echo 0483e0aa8dfb4acfaf269311476ef763 > "$T/root/var/lib/dbus/machine-id"
set_machine_id
check "/etc/machine-id" "$id" "$(cat "$T/root/etc/machine-id")"
check "D-Bus file" "$id" "$(cat "$T/root/var/lib/dbus/machine-id")"

reset; dt_serial a6fb4b26
: > "$T/root/etc/machine-id"
ln -s /etc/machine-id "$T/root/var/lib/dbus/machine-id"
set_machine_id
check "empty /etc/machine-id" "$id" "$(cat "$T/root/etc/machine-id")"
[ -L "$T/root/var/lib/dbus/machine-id" ] && r=link || r=file
check "D-Bus link kept" link "$r"

reset
echo keep > "$T/root/etc/machine-id"
set_machine_id
check "no serial: left alone" keep "$(cat "$T/root/etc/machine-id")"

[ "$fail" = 0 ] && echo "all passed" || echo "FAILED"
exit "$fail"
