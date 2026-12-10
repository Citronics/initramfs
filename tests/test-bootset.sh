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

printf 'deviceinfo_arch="armv7"\n' > "$T/deviceinfo.fp2"
printf 'deviceinfo_arch="aarch64"\ndeviceinfo_dtb=""\n' > "$T/deviceinfo.arm64"
export CITRONICS_NO_UBOOT_ENV=1 CITRONICS_BOOT="$T/boot" CITRONICS_CMDLINE="$T/cmdline" \
	CITRONICS_VARDIR="$T/var" CITRONICS_APT_CONF="$T/apt.conf" \
	CITRONICS_KERNEL_LIB="$T/lib" CITRONICS_DEVICEINFO="$T/deviceinfo.fp2"
B=$T/boot
PHONE=qcom-msm8974pro-fairphone-fp2.dtb
RIG=qcom-msm8974pro-fairphone-fp2-rig.dtb
OLD=qcom/msm8974-fairphone-fp2.dtb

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
mkdir "$B/qcom"; ln "$B/$PHONE" "$B/$OLD"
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
check "set holds the phone tree for the original U-Boot, linked" "$(stat -c %i "$B/2.0_1/$PHONE")" "$(stat -c %i "$B/2.0_1/$OLD" 2>&1)"
check "bootset argument" "citronics.bootset=2.0_1" "$(grep -o 'citronics.bootset=[^ ]*' "$B/extlinux/extlinux.conf" | sort -u)"
check "boots" yes "$(boots)"
check "set DTB is the package's" "2.0-rig" "$(tail -c +5 "$B/2.0_1/$RIG")"
check "set DTB not linked to the package's" 1 "$(stat -c %h "$B/2.0_1/$RIG")"
check "package vmlinuz moved into the set" no "$([ -e "$B/vmlinuz-2.0" ] && echo yes || echo no)"
check "apt keeps both kernels" "2 2" "$(grep -c 'linux-(image|modules)-[12]\\.0\$' "$T/apt.conf") $(grep -c '"' "$T/apt.conf")"
check "flat files of the rescue label kept" "yes" "$([ -f "$B/zImage-rescue" ] && [ -f "$B/$RIG" ] && echo yes)"
check "flat trees of previous kept" yes "$([ -f "$B/$PHONE" ] && [ -f "$B/$OLD" ] && echo yes)"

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
check "flat tree for the original U-Boot removed" no "$([ -e "$B/$OLD" ] || [ -e "$B/qcom" ] && echo yes || echo no)"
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
mv "$B/4.0_4/$OLD" "$T/old.dtb"
check "phone tree for the original U-Boot missing" no "$(boots)"
mv "$T/old.dtb" "$B/4.0_4/$OLD"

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
	append rootfs=UUID=r bootpart=UUID=b msm.vram=192m

# The carrier board
label lime-rig
	kernel /zImage
	fdt /$RIG
	initrd /initramfs.gz
	append rootfs=UUID=r bootpart=UUID=b cpufreq.default_governor=schedutil

# A release candidate, by hand
label lime-rig-rc
	kernel /rc/zImage
	fdt /rc/$RIG
	initrd /rc/initramfs.gz
EOF
zimage 1.0 "$B/zImage"; dtb 1.0 "$B/$PHONE"; dtb 1.0 "$B/$RIG"; initrd 1.0 "$B/initramfs.gz"
echo 1.0 > "$T/var/boot-kernel"; : > "$T/cmdline"
kernel 2.0; initrd 2.0 "$T/i2.gz"
bs install 2.0 "$T/i2.gz"
check "fdt of each label follows the set" "/2.0_1/$PHONE /2.0_1/$RIG /$RIG" \
	"$(label_key postmarketOS fdt) $(label_key lime-rig fdt) $(label_key previous fdt)"
check "kernel of each label follows the set" "/2.0_1/zImage /2.0_1/zImage" "$(label_kernel postmarketOS) $(label_kernel lime-rig)"
check "boots" yes "$(boots)"
check "unmanaged label untouched" "/rc/zImage /rc/$RIG" "$(label_kernel lime-rig-rc) $(label_key lime-rig-rc fdt)"

C=$B/extlinux/extlinux.conf
rc_block() { awk '/^# A release candidate/{p=1} p && /^$/{exit} p' "$C"; }
cp "$C" "$T/conf.fdt"
rc_block > "$T/rc.block"
cp -a "$B" "$T/boot.mig"; cp -a "$T/var" "$T/var.mig"

echo "migrate without citronics.carrier= on the command line"
echo "console=ttyMSM0 citronics.bootset=2.0_1" > "$T/cmdline"
: > "$T/mig.log"
sh "$BS" migrate 2>"$T/mig.log"
check "exit status" 0 "$?"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.fdt" "$C")"
check "says so once" 1 "$(grep -c 'does not choose' "$T/mig.log")"
check "status: layout" "label lime-rig, device tree /2.0_1/$RIG" "$(bs status | sed -n 's/^layout *//p')"

echo "migrate under the U-Boot that chooses the device tree"
echo "console=ttyMSM0 citronics.carrier=limeboard citronics.battery=0 citronics.display=0 citronics.bootset=2.0_1" > "$T/cmdline"
check "status: migration pending" "label lime-rig, device tree /2.0_1/$RIG (citronics-bootset migrate makes U-Boot choose it)" \
	"$(bs status | sed -n 's/^layout *//p')"
bs migrate
check "exit status" 0 "$?"
check "default label" "Fairphone2" "$(awk '$1=="default"{print $2}' "$C")"
check "one default line" 1 "$(grep -c '^default' "$C")"
check "old labels gone" "" "$(grep -E '^label (postmarketOS|lime-rig)$' "$C")"
check "kernel, fdtdir, initrd" "/2.0_1/zImage /2.0_1/ /2.0_1/initramfs.gz" \
	"$(label_kernel Fairphone2) $(label_key Fairphone2 fdtdir) $(label_key Fairphone2 initrd)"
check "no fdt line" "" "$(label_key Fairphone2 fdt)"
check "phone tree for the original U-Boot added to the set" "$(stat -c %i "$B/2.0_1/$PHONE")" "$(stat -c %i "$B/2.0_1/$OLD" 2>&1)"
check "append of postmarketOS, managed arguments kept" \
	'append rootfs=UUID=r bootpart=UUID=b msm.vram=192m panic=10 watchdog.open_timeout=420 softdog.soft_margin=420 softdog.soft_active_on_boot=${upgrade_available} citronics.bootset=2.0_1' \
	"$(awk '$1=="label"{c=$2} c=="Fairphone2" && $1=="append"' "$C" | tr -d '\t')"
check "previous on the flat layout, which lacks the phone tree, kept as it was" \
	"$(awk '/^label previous/{p=1} p' "$T/conf.fdt")" "$(awk '/^label previous/{p=1} p' "$C")"
check "one marker" 1 "$(grep -c '^# citronics-bootset' "$C")"
check "no double blank lines" 0 "$(awk 'prev=="" && $0=="" && NR>1{n++} {prev=$0} END{print n+0}' "$C")"
check "previous is last" "previous" "$(awk '$1=="label"{l=$2} END{print l}' "$C")"
check "unmanaged label and its comment untouched" "" "$(rc_block | diff "$T/rc.block" -)"
check "comment of lime-rig dropped" 0 "$(grep -c 'carrier board' "$C")"
check "boots" yes "$(boots)"
check "previous files there" yes "$([ -s "$B/zImage" ] && [ -s "$B/initramfs.gz" ] && [ -s "$B/$RIG" ] && echo yes)"
check "no temporary files" "extlinux.conf extlinux.conf.old" "$(ls "$B/extlinux" | tr '\n' ' ' | sed 's/ $//')"
check "status: layout" "label Fairphone2, device trees in /2.0_1/, chosen by U-Boot" "$(bs status | sed -n 's/^layout *//p')"
check "status: carrier" "limeboard (from U-Boot)" "$(bs status | sed -n 's/^carrier *//p')"

echo "migrate again: nothing to do"
cp "$C" "$T/conf.one"
: > "$T/mig.log"
sh "$BS" migrate 2>"$T/mig.log"
check "exit status" 0 "$?"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.one" "$C")"
check "silent" "" "$(cat "$T/mig.log")"

echo "an update after the migration"
kernel 3.0; initrd 3.0 "$T/i3.gz"
bs install 3.0 "$T/i3.gz"
check "Fairphone2 follows the set" "/3.0_2/zImage /3.0_2/" "$(label_kernel Fairphone2) $(label_key Fairphone2 fdtdir)"
check "previous is the running set" "/2.0_1/zImage /2.0_1/" "$(prev_kernel) $(label_key previous fdtdir)"
check "the set holds both FP2 trees" "3.0-phone 3.0-rig" "$(tail -c +5 "$B/3.0_2/$PHONE") $(tail -c +5 "$B/3.0_2/$RIG")"
check "boots" yes "$(boots)"

restore_mig() { rm -rf "$B" "$T/var"; cp -a "$T/boot.mig" "$B"; cp -a "$T/var.mig" "$T/var"; }

echo "migrate with a previous boot set: previous follows the new layout"
restore_mig
echo "citronics.bootset=2.0_1" > "$T/cmdline"
bs mark-good
kernel 3.0; initrd 3.0 "$T/i3.gz"
bs install 3.0 "$T/i3.gz"
check "old layout: previous is 2.0_1" "/2.0_1/zImage /2.0_1/$RIG" "$(prev_kernel) $(label_key previous fdt)"
echo "citronics.carrier=none citronics.battery=1 citronics.display=1 citronics.bootset=3.0_2" > "$T/cmdline"
bs mark-good
bs migrate
check "exit status" 0 "$?"
check "default label" "/3.0_2/zImage /3.0_2/" "$(label_kernel Fairphone2) $(label_key Fairphone2 fdtdir)"
check "previous label" "/2.0_1/zImage /2.0_1/ /2.0_1/initramfs.gz" \
	"$(prev_kernel) $(label_key previous fdtdir) $(label_key previous initrd)"
check "previous: no fdt line" "" "$(label_key previous fdt)"
check "previous: append of the default, its set's bootset" \
	'append rootfs=UUID=r bootpart=UUID=b msm.vram=192m panic=10 watchdog.open_timeout=420 softdog.soft_margin=420 softdog.soft_active_on_boot=${upgrade_available} citronics.bootset=2.0_1' \
	"$(awk '$1=="label"{c=$2} c=="previous" && $1=="append"' "$C" | tr -d '\t')"
check "unmanaged label untouched" "" "$(rc_block | diff "$T/rc.block" -)"
check "boots" yes "$(boots)"

echo "migrate with a previous label that cannot boot: no fallback kept"
restore_mig
rm "$B/$RIG"
echo "citronics.carrier=none citronics.bootset=2.0_1" > "$T/cmdline"
: > "$T/mig.log"
sh "$BS" migrate 2>"$T/mig.log"
check "exit status" 0 "$?"
check "default label" "/2.0_1/zImage /2.0_1/" "$(label_kernel Fairphone2) $(label_key Fairphone2 fdtdir)"
check "no previous label" "" "$(prev_kernel)"
check "warned" 1 "$(grep -c 'no fallback kept' "$T/mig.log")"

echo "migrate when the default set lacks a tree that its kernel package lacks too: refused"
restore_mig
rm "$B/2.0_1/$PHONE"
mv "$T/lib/linux-image-2.0/$PHONE" "$T/phone.pkg"
sh "$BS" migrate 2>>"$T/log"
check "exit status" 1 "$?"
mv "$T/phone.pkg" "$T/lib/linux-image-2.0/$PHONE"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.fdt" "$C")"
check "no temporary files" "$(ls "$T/boot.mig/extlinux")" "$(ls "$B/extlinux")"

echo "migrate when the default label is not a Fairphone 2 one"
restore_mig
sed -i 's/^default lime-rig$/default lime-rig-rc/' "$C"; cp "$C" "$T/conf.rc"
bs migrate
check "exit status" 0 "$?"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.rc" "$C")"

echo "migrate with the default line after the labels: refused"
restore_mig
{ grep -v '^default' "$T/conf.fdt"; echo "default lime-rig"; } > "$C"
cp "$C" "$T/conf.late"
sh "$BS" migrate 2>>"$T/log"
check "exit status" 1 "$?"
check "extlinux.conf unchanged" "" "$(diff "$T/conf.late" "$C")"
check "no temporary files" "$(ls "$T/boot.mig/extlinux")" "$(ls "$B/extlinux")"

echo "migrate with lime-rig alone"
restore_mig
awk '/^label postmarketOS/{s=1} /^# The carrier board/{s=0} !s' "$T/conf.fdt" | sed 's/^default .*/default lime-rig/' > "$C"
bs migrate
check "append of lime-rig" "1" "$(awk '$1=="label"{c=$2} c=="Fairphone2" && /cpufreq.default_governor=schedutil/' "$C" | wc -l)"
check "boots" yes "$(boots)"

echo "migrate with postmarketOS alone: the carrier tree comes from the kernel package"
restore_mig
awk '/^# The carrier board/{s=1} /^# A release candidate/{s=0} !s' "$T/conf.fdt" | sed 's/^default .*/default postmarketOS/' > "$C"
rm "$B/2.0_1/$RIG"
cp "$C" "$T/conf.pmos"
echo "citronics.carrier=none citronics.bootset=2.0_1" > "$T/cmdline"
mv "$T/lib/linux-image-2.0" "$T/lib.2.0"
sh "$BS" migrate 2>>"$T/log"
check "without the package: exit status" 1 "$?"
check "without the package: extlinux.conf unchanged" "" "$(diff "$T/conf.pmos" "$C")"
mkdir -p "$T/lib/linux-image-2.0/qcom"; cp "$T/lib.2.0/$RIG" "$T/lib/linux-image-2.0/qcom/"
bs migrate
check "exit status" 0 "$?"
check "carrier tree from the package's qcom/" "2.0-rig" "$(tail -c +5 "$B/2.0_1/$RIG")"
check "default label" "Fairphone2 /2.0_1/" "$(awk '$1=="default"{print $2}' "$C") $(label_key Fairphone2 fdtdir)"
check "boots" yes "$(boots)"
rm -rf "$T/lib/linux-image-2.0"; mv "$T/lib.2.0" "$T/lib/linux-image-2.0"

echo "an arm64 board without deviceinfo_dtb is no Fairphone 2"
export CITRONICS_DEVICEINFO="$T/deviceinfo.arm64"
FP3=sdm632-fairphone-fp3.dtb
rm -rf "$B" "$T/var" "$T/lib"; mkdir -p "$B/extlinux" "$T/var"
cat > "$C" <<EOF
default fp3

label fp3
	kernel /Image.gz
	fdt /$FP3
	initrd /initramfs.gz
	append rootfs=UUID=r
EOF
echo 1.0 | gzip > "$B/Image.gz"; dtb 1.0 "$B/$FP3"; initrd 1.0 "$B/initramfs.gz"
echo 1.0 > "$T/var/boot-kernel"; : > "$T/cmdline"
echo 2.0 | gzip > "$B/vmlinuz-2.0"
mkdir -p "$T/lib/linux-image-2.0/qcom"
dtb 2.0-fp3 "$T/lib/linux-image-2.0/qcom/$FP3"
dtb 2.0-phone "$T/lib/linux-image-2.0/qcom/$PHONE"; dtb 2.0-rig "$T/lib/linux-image-2.0/qcom/$RIG"
initrd 2.0 "$T/i2.gz"
bs install 2.0 "$T/i2.gz"
check "fdt label follows the set" "/2.0_1/Image.gz /2.0_1/$FP3" "$(label_kernel fp3) $(label_key fp3 fdt)"
check "the set holds only its tree" "Image.gz initramfs.gz $FP3" "$(ls "$B/2.0_1" | tr '\n' ' ' | sed 's/ $//')"
check "boots" yes "$(boots)"
sed -i "s|fdt /2.0_1/$FP3|fdtdir /2.0_1/|" "$C"
check "fdtdir: one tree is enough" yes "$(boots)"
echo "citronics.carrier=none citronics.bootset=2.0_1" > "$T/cmdline"
cp "$C" "$T/conf.fp3"
bs migrate
check "migrate changes nothing" "" "$(diff "$T/conf.fp3" "$C")"

echo "the initramfs hook copies both FP2 trees on the FP2 only"
copy_dtb() {				# copy_dtb <deviceinfo>
	rm -rf "$T/dest"; mkdir -p "$T/dest"
	sed -e "s|/usr/share/initramfs-tools/hook-functions|/dev/null|" \
		-e "s|/usr/share/carrierinfo/carrierinfo|$T/none|g" \
		-e "s|/usr/share/deviceinfo/deviceinfo|$1|g" -e "s|/etc/deviceinfo|$T/none|g" \
		-e "s|/usr/lib/linux-image-|$T/lib/linux-image-|g" \
		"$HERE/../initramfs/etc/initramfs-tools/hooks/02-copy-dtb" > "$T/02-copy-dtb"
	DESTDIR=$T/dest version=2.0 sh "$T/02-copy-dtb" >>"$T/log" 2>&1
	ls "$T/dest/boot" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'
}
check "FP2" "$PHONE $RIG" "$(copy_dtb "$T/deviceinfo.fp2")"
check "arm64 without deviceinfo_dtb" "" "$(copy_dtb "$T/deviceinfo.arm64")"
printf 'deviceinfo_arch="aarch64"\ndeviceinfo_dtb="%s"\n' "$FP3" > "$T/deviceinfo.fp3"
check "FP3" "$FP3" "$(copy_dtb "$T/deviceinfo.fp3")"

[ "$fail" = 0 ] && echo "all tests passed" || { echo "--- log"; cat "$T/log"; }
exit "$fail"
