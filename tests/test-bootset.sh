#!/bin/sh
# Tests for citronics-bootset: boot sets, the previous label, and that an
# update killed at any point leaves a /boot that boots. Runs anywhere: /boot,
# the kernel packages and the kernel command line are faked.
#
#   sh tests/test-bootset.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BS="$HERE/../initramfs/usr/sbin/citronics-bootset"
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

export CITRONICS_NO_UBOOT_ENV=1 CITRONICS_BOOT="$T/boot" CITRONICS_CMDLINE="$T/cmdline" \
	CITRONICS_VARDIR="$T/var" CITRONICS_APT_CONF="$T/apt.conf" \
	CITRONICS_KERNEL_LIB="$T/lib"
B=$T/boot
PHONE=qcom-msm8974pro-fairphone-fp2.dtb
RIG=qcom-msm8974pro-fairphone-fp2-rig.dtb

zimage() { { head -c 36 /dev/zero; printf '\030\050\157\001'; echo "$1"; } > "$2"; }
dtb() { { printf '\320\015\376\355'; echo "$1"; } > "$2"; }
initrd() {
	mkdir -p "$T/ir" && echo "$1" > "$T/ir/init"
	(cd "$T/ir" && echo init | busybox cpio -o -H newc 2>/dev/null) | gzip > "$2"
}
# kernel <kver>: what a kernel package installs
kernel() {
	zimage "$1" "$B/vmlinuz-$1"
	mkdir -p "$T/lib/linux-image-$1"
	dtb "$1-phone" "$T/lib/linux-image-$1/$PHONE"
	dtb "$1-rig" "$T/lib/linux-image-$1/$RIG"
}
bs() { sh "$BS" "$@" 2>>"$T/log"; }
# label_key <label> <key>
label_key() { awk -v l="$1" -v k="$2" '$1=="label"{c=$2} c==l && $1==k{print $2}' "$B/extlinux/extlinux.conf"; }
default_kernel() { label_key Fairphone2 kernel; }
prev_kernel() { label_key previous kernel; }
label_kernel() { label_key "$1" kernel; }
boots() { bs check >/dev/null && echo yes || echo no; }

# An image made before boot sets: flat files, kernel 1.0
mkdir -p "$B/extlinux" "$T/var"
cat > "$B/extlinux/extlinux.conf" <<EOF
default Fairphone2

label Fairphone2
	kernel /zImage
	fdtdir /
	initrd /initramfs.gz
	append rootfs=UUID=r bootpart=UUID=b

label rescue
	kernel /zImage-rescue
	fdt /$RIG
	initrd /initramfs-rescue.gz
EOF
zimage 1.0 "$B/zImage"; dtb 1.0 "$B/$PHONE"; dtb 1.0 "$B/$RIG"; initrd 1.0 "$B/initramfs.gz"
zimage rescue "$B/zImage-rescue"; initrd rescue "$B/initramfs-rescue.gz"
echo 1.0 > "$T/var/boot-kernel"
: > "$T/cmdline"

echo "first update, from the flat layout"
kernel 2.0; initrd 2.0 "$T/i2.gz"
bs install 2.0 "$T/i2.gz"
check "default label" "/2.0_1/zImage" "$(default_kernel)"
check "default label's device trees" "/2.0_1/" "$(label_key Fairphone2 fdtdir)"
check "unmanaged label" "/zImage-rescue" "$(label_kernel rescue)"
check "previous label" "/zImage" "$(prev_kernel)"
check "previous label's device trees, flat" "/" "$(label_key previous fdtdir)"
check "set holds both FP2 trees" "2.0-phone 2.0-rig" "$(tail -c +5 "$B/2.0_1/$PHONE") $(tail -c +5 "$B/2.0_1/$RIG")"
check "bootset argument" "citronics.bootset=2.0_1" "$(grep -o 'citronics.bootset=[^ ]*' "$B/extlinux/extlinux.conf" | sort -u)"
check "boots" yes "$(boots)"
check "set DTB is the package's" "2.0-rig" "$(tail -c +5 "$B/2.0_1/$RIG")"
check "set DTB not linked to the package's" 1 "$(stat -c %h "$B/2.0_1/$RIG")"
check "package vmlinuz moved into the set" no "$([ -e "$B/vmlinuz-2.0" ] && echo yes || echo no)"
check "apt keeps both kernels" "2 2" "$(grep -c 'linux-(image|modules)-[12]\\.0\$' "$T/apt.conf") $(grep -c '"' "$T/apt.conf")"
check "flat files of the rescue label kept" "yes" "$([ -f "$B/zImage-rescue" ] && [ -f "$B/$RIG" ] && echo yes)"
check "flat trees of previous kept" yes "$([ -f "$B/$PHONE" ] && echo yes)"

echo "second update before any boot: the previous label keeps the flat layout"
kernel 3.0; initrd 3.0 "$T/i3.gz"
bs install 3.0 "$T/i3.gz"
check "default label" "/3.0_2/zImage" "$(default_kernel)"
check "previous label" "/zImage" "$(prev_kernel)"
check "set never booted removed" no "$([ -d "$B/2.0_1" ] && echo yes || echo no)"

echo "after a boot of 3.0_2, the next update falls back to it"
echo "console=ttyMSM0 citronics.bootset=3.0_2" > "$T/cmdline"
bs mark-good
check "marked" yes "$([ -f "$B/3.0_2/booted" ] && echo yes)"
kernel 4.0; initrd 4.0 "$T/i4.gz"
bs install 4.0 "$T/i4.gz"
check "default label" "/4.0_3/zImage" "$(default_kernel)"
check "previous label" "/3.0_2/zImage" "$(prev_kernel)"
check "flat kernel removed" no "$([ -e "$B/zImage" ] && echo yes || echo no)"
check "rescue files kept" yes "$([ -f "$B/zImage-rescue" ] && [ -f "$B/$RIG" ] && echo yes)"
check "flat tree nothing names removed" no "$([ -e "$B/$PHONE" ] && echo yes || echo no)"
check "previous label's device trees" "/3.0_2/" "$(label_key previous fdtdir)"
check "boot kernel recorded" 4.0 "$(cat "$T/var/boot-kernel")"

echo "a new initramfs for the boot kernel"
initrd 4.0b "$T/i4b.gz"
bs refresh 4.0 "$T/i4b.gz"
check "default label" "/4.0_4/zImage" "$(default_kernel)"
check "previous stays the booted set" "/3.0_2/zImage" "$(prev_kernel)"
check "kernel shared with the set it replaces" "4.0" "$(tail -c +41 "$B/4.0_4/zImage")"
check "boots" yes "$(boots)"

echo "kernel arguments of managed labels"
check "panic and watchdog deadline (default, previous)" "2 2" "$(grep -c ' panic=10 ' "$B/extlinux/extlinux.conf") $(grep -c 'watchdog.open_timeout=420 ' "$B/extlinux/extlinux.conf")"
check "softdog armed by U-Boot on trial boots" 2 "$(grep -c ' softdog.soft_margin=420 softdog.soft_active_on_boot=${upgrade_available} ' "$B/extlinux/extlinux.conf")"
check "only once" 0 "$(grep -c 'panic=10.*panic=10' "$B/extlinux/extlinux.conf")"

echo "booted on the previous set, the default one never booted: back to the previous set"
cp -a "$B" "$T/boot.fb"; cp -a "$T/var" "$T/var.fb"
echo "citronics.bootset=3.0_2" > "$T/cmdline"
bs mark-good
check "default label" "/3.0_2/zImage" "$(default_kernel)"
check "no previous label" "" "$(prev_kernel)"
check "failed set recorded" "4.0_4" "$(cut -d' ' -f1 "$T/var/failed-boot-sets")"
check "failed set removed" no "$([ -d "$B/4.0_4" ] && echo yes || echo no)"
check "boots" yes "$(boots)"
rm -rf "$B" "$T/var"; mv "$T/boot.fb" "$B"; mv "$T/var.fb" "$T/var"
echo "citronics.bootset=4.0_4" > "$T/cmdline"
bs mark-good
echo "citronics.bootset=3.0_2" > "$T/cmdline"
bs mark-good
check "previous chosen by hand, the default has booted: stays" "/4.0_4/zImage" "$(default_kernel)"
echo "citronics.bootset=4.0_4" > "$T/cmdline"

echo "check rejects an fdtdir set without one of the FP2 trees"
mv "$B/4.0_4/$PHONE" "$T/phone.dtb"
check "phone tree missing" no "$(boots)"
mv "$T/phone.dtb" "$B/4.0_4/$PHONE"; mv "$B/4.0_4/$RIG" "$T/rig.dtb"; echo junk > "$B/4.0_4/$RIG"
check "carrier tree invalid" no "$(boots)"
mv -f "$T/rig.dtb" "$B/4.0_4/$RIG"
check "both trees" yes "$(boots)"

echo "rejected updates leave /boot as it was"
cp "$B/extlinux/extlinux.conf" "$T/conf.before"
kernel 5.0; initrd 5.0 "$T/i5.gz"; head -c $(($(wc -c < "$T/i5.gz") / 2)) "$T/i5.gz" > "$T/bad.gz"
bs install 5.0 "$T/bad.gz"
check "truncated initramfs refused" "/4.0_4/zImage" "$(default_kernel)"
echo hello | gzip > "$T/noinit.gz"
bs install 5.0 "$T/noinit.gz"
check "initramfs without init refused" "/4.0_4/zImage" "$(default_kernel)"
rm "$T/lib/linux-image-5.0/$RIG"; initrd 5.0 "$T/i5.gz"
bs install 5.0 "$T/i5.gz"
check "kernel package without the rig DTB refused" "/4.0_4/zImage" "$(default_kernel)"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.before" "$B/extlinux/extlinux.conf")"
check "package vmlinuz given back" yes "$([ -f "$B/vmlinuz-5.0" ] && echo yes)"
dtb 5.0-rig "$T/lib/linux-image-5.0/$RIG"

echo "an update killed at any point boots the old or the new set"
cp -a "$B" "$T/boot.snap"; cp -a "$T/var" "$T/var.snap"
for point in set-kernel-initramfs set-complete before-rename after-rename; do
	rm -rf "$B" "$T/var"; cp -a "$T/boot.snap" "$B"; cp -a "$T/var.snap" "$T/var"
	initrd 5.0 "$T/i5.gz"
	CITRONICS_BOOTSET_FAULT=$point sh "$BS" install 5.0 "$T/i5.gz" 2>>"$T/log"
	k=$(default_kernel)
	case "$k" in /4.0_4/zImage | /5.0_*/zImage) r=ok ;; *) r="$k" ;; esac
	check "killed at $point: default label" ok "$r"
	check "killed at $point: boots" yes "$(boots)"
	initrd 5.0 "$T/i5.gz"
	bs install 5.0 "$T/i5.gz"
	case "$(default_kernel)" in /5.0_*/zImage) r=ok ;; *) r="$(default_kernel)" ;; esac
	check "killed at $point: the retry installs 5.0" ok "$r"
	check "killed at $point: one set per label" 2 "$(ls -d "$B"/*_* | wc -l)"
done

echo "labels with fdt lines"
rm -rf "$B" "$T/var" "$T/lib"; mkdir -p "$B/extlinux" "$T/var"
cat > "$B/extlinux/extlinux.conf" <<EOF
default lime-rig

label postmarketOS
	kernel /zImage
	fdt /$PHONE
	initrd /initramfs.gz
	append rootfs=UUID=r bootpart=UUID=b

label lime-rig
	kernel /zImage
	fdt /$RIG
	initrd /initramfs.gz
	append rootfs=UUID=r bootpart=UUID=b
EOF
zimage 1.0 "$B/zImage"; dtb 1.0 "$B/$PHONE"; dtb 1.0 "$B/$RIG"; initrd 1.0 "$B/initramfs.gz"
echo 1.0 > "$T/var/boot-kernel"; : > "$T/cmdline"
kernel 2.0; initrd 2.0 "$T/i2.gz"
bs install 2.0 "$T/i2.gz"
check "fdt of each label follows the set" "/2.0_1/$PHONE /2.0_1/$RIG /$RIG" \
	"$(label_key postmarketOS fdt) $(label_key lime-rig fdt) $(label_key previous fdt)"
check "kernel of each label follows the set" "/2.0_1/zImage /2.0_1/zImage" "$(label_kernel postmarketOS) $(label_kernel lime-rig)"
check "boots" yes "$(boots)"

[ "$fail" = 0 ] && echo "all tests passed" || { echo "--- log"; cat "$T/log"; }
exit "$fail"
