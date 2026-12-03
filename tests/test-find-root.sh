#!/bin/sh
# Tests for the root search of the init (functions.sh: rootfs=UUID=... and
# the like). Runs anywhere, no device, no root: sysfs, /dev, blkid, kpartx
# and parted are faked.
#
#   sh tests/test-find-root.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FUNCS="$HERE/../initramfs/usr/share/citronics-initramfs/functions.sh"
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

# --- fakes -----------------------------------------------------------------
SYSFS="$T/sys"
DEVDIR="$T/dev"
CMDLINE=""
. "$FUNCS"

get_kernel_param() {
	for word in $CMDLINE; do
		case "$word" in "$1"=*) echo "${word#*=}"; return ;; esac
	done
}
echo_kmsg() { :; }
modprobe() { :; }

# blkid -o value -s KEY DEV: from $T/fs/<device name>
blkid() {
	local key="$4" dev="$5" f
	f="$T/fs/$(echo "${dev#"$DEVDIR"/}" | tr / _)"
	[ -f "$f" ] && sed -n "s/^$key=//p" "$f"
}
# kpartx -asf|-d <userdata>: the image's partitions, when it has some
kpartx() {
	local ud="${2##*/}"
	echo "kpartx $1 $ud" >> "$T/calls"
	case "$1" in
	-asf) [ -f "$T/image-in-$ud" ] || return 0
	      mkdir -p "$DEVDIR/mapper"
	      : > "$DEVDIR/mapper/${ud}p1"; : > "$DEVDIR/mapper/${ud}p2" ;;
	-d)   rm -f "$DEVDIR/mapper/${ud}p"* ;;
	esac
}
parted() {
	case "$*" in
	*" print free") [ -f "$T/free-${2##*/}" ] && printf 'x\n  1.0GB 2.0GB 1.0GB Free Space\nx\n' || printf 'x\nx\nx\n' ;;
	*) echo "parted $*" >> "$T/calls" ;;
	esac
}
SLEEPS=0
sleep() { SLEEPS=$((SLEEPS + 1)); [ -n "${ON_SLEEP:-}" ] && [ "$SLEEPS" = "$ON_SLEEP_AT" ] && $ON_SLEEP; return 0; }

reset() {
	rm -rf "$T/sys" "$T/dev" "$T/fs" "$T/calls" "$T"/image-in-* "$T"/free-*
	mkdir -p "$T/sys/class/block" "$T/sys/bus/usb/drivers/usb-storage" "$T/dev" "$T/fs"
	: > "$T/calls"
	SLEEPS=0 ON_SLEEP="" ON_SLEEP_AT=0 CMDLINE=""
}

# disk <name> <device dir> [type]: a disk under a fake device path
disk() {
	local d="$T/sys/devices/$2/block/$1"
	mkdir -p "$d/device"
	[ $# -ge 3 ] && echo "$3" > "$d/device/type"
	ln -s "$d" "$T/sys/class/block/$1"
	: > "$T/dev/$1"
}
# part <disk> <partition> <number> [partname]
part() {
	local d
	d="$(readlink -f "$T/sys/class/block/$1")/$2"
	mkdir -p "$d"
	echo "$3" > "$d/partition"
	{ echo "DEVTYPE=partition"; [ $# -ge 4 ] && echo "PARTNAME=$4"; } > "$d/uevent"
	ln -s "$d" "$T/sys/class/block/$2"
	: > "$T/dev/$2"
}
# fs <device name> <KEY=value>...
fs() {
	local f
	f="$T/fs/$(echo "$1" | tr / _)"
	shift
	printf '%s\n' "$@" > "$f"
}
emmc() {				# the eMMC, its userdata partition a disk image
	disk mmcblk0 platform/soc/sdhc1/mmc_host/mmc0/mmc0:0001 MMC
	part mmcblk0 mmcblk0p1 1 modem
	part mmcblk0 mmcblk0p20 20 userdata
	fs mmcblk0p1 TYPE=vfat UUID=1111-2222
	touch "$T/image-in-mmcblk0p20"
	fs mapper/mmcblk0p20p1 UUID=b00b-e1 TYPE=ext2
	fs mapper/mmcblk0p20p2 UUID=7007-e1 TYPE=ext4 LABEL=root
}
sdcard() {
	disk mmcblk1 platform/soc/sdhc2/mmc_host/mmc1/mmc1:aaaa SD
	part mmcblk1 mmcblk1p1 1
	part mmcblk1 mmcblk1p2 2
	fs mmcblk1p1 UUID=b00b-e1 TYPE=ext2
	fs mmcblk1p2 UUID=7007-e1 TYPE=ext4 LABEL=root
}
usb_intf() {			# a USB mass storage interface, its disk not there yet
	mkdir -p "$T/sys/bus/usb/drivers/usb-storage/1-1:1.0/host0/target0:0:0/0:0:0:0/block"
}
usbdisk() {
	usb_intf
	disk sda platform/soc/usb/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0 0
	ln -s "$(readlink -f "$T/sys/class/block/sda")" \
		"$T/sys/bus/usb/drivers/usb-storage/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda"
	part sda sda1 1
	part sda sda2 2
	fs sda1 UUID=b00b-e1 TYPE=ext2
	fs sda2 UUID=7007-e1 TYPE=ext4 LABEL=root
}

# --- cases -----------------------------------------------------------------
echo "is_reference"
for v in UUID=1 PARTUUID=1 LABEL=x; do
	is_reference "$v" && r=yes || r=no; check "$v" yes "$r"
done
for v in /dev/mmcblk0p20p2 UUID= ""; do
	is_reference "$v" && r=yes || r=no; check "'$v'" no "$r"
done

echo "image on the eMMC only (userdata)"
reset; emmc
check root mapper/mmcblk0p20p2 "$(wait_for_reference UUID=7007-e1)"
check boot mapper/mmcblk0p20p1 "$(find_reference UUID=b00b-e1 mapper/mmcblk0p20p2)"
check "no wait" 0 "$SLEEPS"

echo "the same image on microSD and eMMC: microSD"
reset; emmc; sdcard
check class sd "$(media_class mmcblk1p2)"
check "eMMC class" emmc "$(media_class mmcblk0p20)"
check root mmcblk1p2 "$(wait_for_reference UUID=7007-e1)"
check boot mmcblk1p1 "$(find_reference UUID=b00b-e1 mmcblk1p2)"

echo "the same image on USB, microSD and eMMC: USB"
reset; emmc; sdcard; usbdisk
check class usb "$(media_class sda2)"
check root sda2 "$(wait_for_reference UUID=7007-e1)"
check boot sda1 "$(find_reference UUID=b00b-e1 sda2)"

echo "boot partition next to the root wins over the search order"
reset; emmc; sdcard; usbdisk; map_userdata_image
check boot mapper/mmcblk0p20p1 "$(find_reference UUID=b00b-e1 mapper/mmcblk0p20p2)"
check boot mmcblk1p1 "$(find_reference UUID=b00b-e1 mmcblk1p2)"

echo "LABEL, and UUID case"
reset; sdcard
check label mmcblk1p2 "$(find_reference LABEL=root)"
check "upper-case UUID" mmcblk1p2 "$(find_reference UUID=7007-E1)"
check "other label" "" "$(find_reference LABEL=Root)"

echo "USB disk still being set up: waited for, then preferred"
reset; emmc; usb_intf
ON_SLEEP=usbdisk ON_SLEEP_AT=2
CMDLINE="rootwait=10"
root=$(wait_for_reference UUID=7007-e1)
check root sda2 "$root"

echo "USB disk that never comes: the eMMC after rootwait"
reset; emmc; usb_intf
CMDLINE="rootwait=3"
check root mapper/mmcblk0p20p2 "$(wait_for_reference UUID=7007-e1)"

echo "nothing holds the reference"
reset; emmc
CMDLINE="rootwait=2"
wait_for_reference UUID=dead >/dev/null && r=found || r=none
check missing none "$r"

echo "filesystem on a bare USB disk"
reset
disk sdb platform/soc/usb/usb1/1-2/1-2:1.0/host1/target1:0:0/1:0:0:0 0
fs sdb UUID=ba5e TYPE=ext4
check "bare disk" sdb "$(find_reference UUID=ba5e)"

echo "eMMC boot areas are not candidates"
reset; emmc
disk mmcblk0boot0 platform/soc/sdhc1/mmc_host/mmc0/mmc0:0001/boot0 MMC
check list "mmcblk0p1 mmcblk0p20" "$(media_devices emmc | tr '\n' ' ' | sed 's/ $//')"

echo "growing the root"
reset; sdcard; touch "$T/free-mmcblk1"; CMDLINE="resize_rootfs=1"
check name mmcblk1p2 "$(grow_root_partition mmcblk1p2)"
check "microSD grown" "parted -f -s $T/dev/mmcblk1 resizepart 2 100%" "$(cat "$T/calls")"

reset; emmc; touch "$T/free-mmcblk0p20"; CMDLINE="resize_rootfs=1"; map_userdata_image; : > "$T/calls"
check name mapper/mmcblk0p20p2 "$(grow_root_partition mapper/mmcblk0p20p2)"
check "image grown" "kpartx -d mmcblk0p20|parted -f -s $T/dev/mmcblk0p20 resizepart 2 100%|kpartx -asf mmcblk0p20" "$(paste -sd'|' "$T/calls")"

reset; emmc; touch "$T/free-mmcblk0"; CMDLINE="resize_rootfs=1"
fs mmcblk0p20 UUID=ba5e TYPE=ext4
check name mmcblk0p20 "$(grow_root_partition mmcblk0p20)"
check "eMMC partition untouched" "" "$(cat "$T/calls")"

reset; sdcard; touch "$T/free-mmcblk1"
check "no resize_rootfs" "" "$(grow_root_partition mmcblk1p2 >/dev/null; cat "$T/calls")"

[ "$fail" = 0 ] && echo "all passed" || echo "FAILED"
exit "$fail"
