#!/bin/sh
# This file will be in /init_functions.sh inside the initramfs.

# clobbering variables by not setting them if they have
# a value already!
CONFIGFS="/config/usb_gadget"
CONFIGFS_ACM_FUNCTION="acm.usb0"
HOST_IP="${unudhcpd_host_ip:-10.0.42.1}"

deviceinfo_getty="${deviceinfo_getty:-}"
carrierinfo_name="${carrierinfo_name:-}"
carrierinfo_codename="${carrierinfo_codename:-}"

get_kernel_param() {
    local param="$1"
    for word in $(cat /proc/cmdline); do
        case "$word" in
            $param=*) echo "${word#*=}"; return ;;
        esac
    done
}

echo_kmsg() {
    echo "$LOG_PREFIX $*" > /dev/kmsg
}

mount_proc_sys_dev() {
    mount -t proc -o nodev,noexec,nosuid proc /proc || echo_kmsg "Couldn't mount /proc"
    mount -t sysfs -o nodev,noexec,nosuid sysfs /sys || echo_kmsg "Couldn't mount /sys"
    mount -t devtmpfs -o mode=0755,nosuid dev /dev || echo_kmsg "Couldn't mount /dev"
    mount -t tmpfs -o nosuid,nodev,mode=0755 run /run || echo_kmsg "Couldn't mount /run"

    mkdir /config
    mount -t configfs -o nodev,noexec,nosuid configfs /config || echo_kmsg "Couldn't mount /config"

    mkdir -p /dev/pts
    mount -t devpts devpts /dev/pts || echo_kmsg "Couldn't mount /dev/pts"

    ln -s /proc/self/fd /dev/fd
}

setup_firmware_path() {
    # Add the citronics-specific path to the firmware search paths.
    # This should be sufficient on kernel 3.10+, before that we need
    # the kernel calling udev (and in our case /usr/lib/firmwareload.sh)
    # to load the firmware for the kernel.
    SYS=/sys/module/firmware_class/parameters/path
    if ! [ -e "$SYS" ]; then
        echo_kmsg "Kernel does not support setting the firmware image search path. Skipping."
        return
    fi
    # shellcheck disable=SC3037
    echo -n /lib/firmware/ >$SYS
}

setup_mdev() {
    # Start mdev daemon
    mdev -d
}

load_modules() {
	local file="$1"
	local modules="$2"
	[ -f "$file" ] && modules="$modules $(grep -v ^\# "$file")"
	modprobe -a $modules
}

fail_halt_boot() {
    debug_shell
    echo_kmsg "Looping forever"
    while true; do
        sleep 1
    done
}

debug_shell() {
    echo_kmsg "Entering debug shell"

    # mount pstore, if possible
    if [ -d /sys/fs/pstore ]; then
        mount -t pstore pstore /sys/fs/pstore || true
    fi

    mount -t debugfs none /sys/kernel/debug || true
    # make a symlink like Android recoveries do
    ln -s /sys/kernel/debug /d

    setup_usb_network
    start_unudhcpd

	cat <<-EOF > /README
	citronics debug shell

	  Device: $carrierinfo_name ($carrierinfo_codename)
	  Kernel: $(uname -r)
	  OS ver: $VERSION
	  initrd: $INITRAMFS_PKG_VERSION
	EOF

	# Display some info
	cat <<-EOF > /etc/profile
	cat /README
	. /functions.sh
	EOF

	cat <<-EOF > /sbin/citronics_getty
	#!/bin/sh
	/bin/sh -l
	EOF
	chmod +x /sbin/citronics_getty

    # Get the console (ttyX) associated with /dev/console
    local active_console
    active_console="$(cat /sys/devices/virtual/tty/tty0/active)"
    # Get a list of all active TTYs include serial ports
    local serial_ports
    serial_ports="$(cat /sys/devices/virtual/tty/console/active)"
    # Get the getty device too (might not be active)
    local getty
    getty="$(echo "$deviceinfo_getty" | cut -d';' -f1)"

    # Run getty's on the consoles
    for tty in $serial_ports; do
        # Some ports we handle explicitly below to make sure we don't
        # accidentally spawn two getty's on them
        if echo "tty0 tty1 $getty" | grep -q "$tty" ; then
            continue
        fi
        run_getty "$tty"
    done

    if [ -n "$getty" ]; then
        run_getty "$getty"
    fi

    # Rewrite tty to tty1 if tty0 is active
    if [ "$active_console" = "tty0" ]; then
        active_console="tty1"
    fi

    # SysRq reboot only (break, then b on the UART): the way out of the debug
    # shell on a board nobody can power-cycle. Other keys stay off, so line
    # noise prints at most the SysRq help.
    echo 128 > /proc/sys/kernel/sysrq

    # Getty on the display
    run_getty "$active_console"

    telnetd -b "${HOST_IP}:23" -l /sbin/citronics_getty &
}

setup_usb_network() {
	# Only run once
	_marker="/tmp/_setup_usb_network"
	[ -e "$_marker" ] && return
	touch "$_marker"
	echo_kmsg "Setup usb network"
	modprobe libcomposite
	setup_usb_network_configfs
}

setup_usb_network_configfs() {
	# See: https://www.kernel.org/doc/Documentation/usb/gadget_configfs.txt
	local skip_udc="$1"

	if ! [ -e "$CONFIGFS" ]; then
		echo_kmsg "$CONFIGFS does not exist, skipping configfs usb gadget"
		return
	fi

	if [ -z "$(get_usb_udc)" ]; then
		echo_kmsg "  No UDC found, skipping usb gadget"
		return
	fi

	# Default values for USB-related deviceinfo variables
	usb_idVendor="${deviceinfo_usb_idVendor:-0x1d6b}"   # default: Linux Foundation.
	usb_idProduct="${deviceinfo_usb_idProduct:-0x0042}"
	usb_serialnumber="${deviceinfo_usb_serialnumber:-citronics}"
	usb_network_function="${deviceinfo_usb_network_function:-ncm.usb0}"
	usb_network_function_fallback="rndis.usb0"

	echo_kmsg "  Setting up USB gadget through configfs"
	# Create an usb gadet configuration
	mkdir $CONFIGFS/g1 || echo_kmsg "  Couldn't create $CONFIGFS/g1"
	echo "$usb_idVendor"  > "$CONFIGFS/g1/idVendor"
	echo "$usb_idProduct" > "$CONFIGFS/g1/idProduct"

	# Create english (0x409) strings
	mkdir $CONFIGFS/g1/strings/0x409 || echo_kmsg "  Couldn't create $CONFIGFS/g1/strings/0x409"

	# shellcheck disable=SC2154
	echo "$deviceinfo_manufacturer" > "$CONFIGFS/g1/strings/0x409/manufacturer"
	echo "$usb_serialnumber"        > "$CONFIGFS/g1/strings/0x409/serialnumber"
	# shellcheck disable=SC2154
	echo "$carrierinfo_name"         > "$CONFIGFS/g1/strings/0x409/product"

	# Create network function.
	if ! mkdir $CONFIGFS/g1/functions/"$usb_network_function"; then
		# Try the fallback function next
		if mkdir $CONFIGFS/g1/functions/"$usb_network_function_fallback"; then
			usb_network_function="$usb_network_function_fallback"
		fi
	fi

	# Create configuration instance for the gadget
	mkdir $CONFIGFS/g1/configs/c.1 \
		|| echo_kmsg "  Couldn't create $CONFIGFS/g1/configs/c.1"
	mkdir $CONFIGFS/g1/configs/c.1/strings/0x409 \
		|| echo_kmsg "  Couldn't create $CONFIGFS/g1/configs/c.1/strings/0x409"
	echo "USB network" > $CONFIGFS/g1/configs/c.1/strings/0x409/configuration \
		|| echo_kmsg "  Couldn't write configration name"

	# Link the network instance to the configuration
	ln -s $CONFIGFS/g1/functions/"$usb_network_function" $CONFIGFS/g1/configs/c.1 \
		|| echo_kmsg "  Couldn't symlink $usb_network_function"

	# Bound to the USB device controller, the gadget appears on the host
	[ -z "$skip_udc" ] && setup_usb_configfs_udc
}

start_unudhcpd() {
	# Only run once
	[ "$(pidof unudhcpd)" ] && return

	# Skip if disabled
	# shellcheck disable=SC2154
	if [ "$deviceinfo_disable_dhcpd" = "true" ]; then
		return
	fi

	local client_ip="${unudhcpd_client_ip:-10.0.42.2}"
	echo_kmsg "Starting unudhcpd with server ip $HOST_IP, client ip: $client_ip"

	# Get usb interface
	usb_network_function="${deviceinfo_usb_network_function:-ncm.usb0}"
	usb_network_function_fallback="rndis.usb0"
	if [ -n "$(cat $CONFIGFS/g1/UDC)" ]; then
		INTERFACE="$(
			cat "$CONFIGFS/g1/functions/$usb_network_function/ifname" 2>/dev/null ||
			cat "$CONFIGFS/g1/functions/$usb_network_function_fallback/ifname" 2>/dev/null ||
			echo ''
		)"
	else
		INTERFACE=""
	fi
	if [ -n "$INTERFACE" ]; then
		ifconfig "$INTERFACE" "$HOST_IP"
	elif ifconfig rndis0 "$HOST_IP" 2>/dev/null; then
		INTERFACE=rndis0
	elif ifconfig usb0 "$HOST_IP" 2>/dev/null; then
		INTERFACE=usb0
	elif ifconfig eth0 "$HOST_IP" 2>/dev/null; then
		INTERFACE=eth0
	fi

	if [ -z "$INTERFACE" ]; then
		echo_kmsg "  Could not find an interface to run a dhcp server on"
		echo_kmsg "  Interfaces:"
		ip link
		return
	fi

	echo_kmsg "  Using interface $INTERFACE"
	echo_kmsg "  Starting the DHCP daemon"
	(
		unudhcpd -i "$INTERFACE" -s "$HOST_IP" -c "$client_ip"
	) &
}

setup_usb_configfs_udc() {
    # Check if there's an USB Device Controller
    local _udc_dev
    _udc_dev="$(get_usb_udc)"

    # Remove any existing UDC to avoid "write error: Resource busy" when setting UDC again
    if [ "$(wc -w <$CONFIGFS/g1/UDC)" -gt 0 ]; then
        echo "" > "$CONFIGFS"/g1/UDC || echo "  Couldn't write to clear UDC"
    fi
    # Link the gadget instance to an USB Device Controller. This activates the gadget.
    echo "$_udc_dev" > "$CONFIGFS"/g1/UDC || echo_kmsg "  Couldn't write new UDC"
}

get_usb_udc() {
    local _udc_dev="${deviceinfo_usb_network_udc:-}"
    if [ -z "$_udc_dev" ]; then
        # shellcheck disable=SC2012
        _udc_dev=$(ls /sys/class/udc | head -1)
    fi

    echo "$_udc_dev"
}

run_getty() {
    {
        while getty -n -l /sbin/citronics_getty "$1" 115200 vt100; do
            sleep 0.2
        done
    } &
}

restore_consoles() {
    # Restore stdout and stderr to their original values if they
    # were stashed
    if [ -e "/proc/1/fd/3" ]; then
        exec 1>&3 2>&4
    elif ! grep -q "citronics.debug-shell" /proc/cmdline; then
        echo_kmsg "Disabling console output again (use 'citronics.debug-shell' to keep it enabled)"
        exec >/dev/null 2>&1
    fi

    echo ratelimit > /proc/sys/kernel/printk_devkmsg
}

get_partition_number() {
    local rootdev="$1"
    echo "$rootdev" | grep -oE 'p[0-9]+$' | sed 's/^p//'
}

has_unallocated_space() {
    parted -s "$1" print free | tail -n2 | \
            head -n1 | grep -qi "free space"
}

map_and_resize_root_partition() {
    local rootfs part_num rootfs_path base_device mapper_path output
    local timeout=10
    local delay=1

    rootfs=$(get_kernel_param "rootfs")
    rootfs=${rootfs#/dev/}
    rootfs_path="/dev/$rootfs"

    part_num=$(get_partition_number "$rootfs_path")
    base_device=$(echo "$rootfs_path" | sed -E "s/p${part_num}$//")
    mapper_path="/dev/mapper/${base_device##/dev/}p${part_num}"

    echo_kmsg "Waiting for rootfs device: $base_device"

    # Wait up to 10 seconds for the rootfs device to appear
    for i in $(seq 1 $timeout); do
        if [ -b "$base_device" ]; then
            echo_kmsg "Found rootfs device: $base_device"
            break
        fi
        sleep $delay
    done

    if [ ! -b "$base_device" ]; then
        echo_kmsg "Timeout waiting for rootfs device: $base_device"
        return 1
    fi

    if has_unallocated_space "$base_device"; then
        if [ "$(get_kernel_param "resize_rootfs")" = "1" ]; then
            echo_kmsg "Resizing root partition $mapper_path on device $base_device"
            kpartx -d "$base_device"
            parted -f -s "$base_device" resizepart 2 100%
            sleep 1
            kpartx -asf "$base_device"
            sleep 1
            resize2fs "$mapper_path"
        else
            echo_kmsg "resize_rootfs=1 not set, skipping resize for $mapper_path"
            kpartx -asf "$base_device"
        fi
    else
        echo_kmsg "No resizing needed for root partition $mapper_path"
        kpartx -asf "$base_device"  # Ensure partitions are still mapped
    fi

    # --- Create symlinks (ex: /dev/mmcblk0p20p2 -> /dev/mapper/mmcblk0p20p2) ---
    if echo "$rootfs" | grep -qE '^mmcblk[0-9]+p[0-9]+p[0-9]+$'; then
        echo_kmsg "Creating subpartition symlinks for $base_device"
        for dev in /dev/mapper/$(basename "$base_device")p*; do
            ln -sf "$dev" "/dev/$(basename "$dev")"
        done
    else
        echo_kmsg "No subpartition mapping required for $rootfs"
    fi
}

mount_rootfs() {
    local rootfs
    rootfs=$(get_kernel_param "rootfs")
    # Wait for the rootfs device to be available, with a timeout of 10 seconds
    local rootfs_device="$rootfs"
    local timeout=20
    while [ ! -e "$rootfs_device" ] && [ $timeout -gt 0 ]; do
        echo_kmsg "Waiting for $rootfs_device to be available..."
        sleep 1
        timeout=$((timeout - 1))
    done

    if [ -e "$rootfs_device" ]; then
        mount "$rootfs_device" /sysroot
    else
        echo_kmsg "Device $rootfs_device not available after 10 seconds, cannot mount rootfs."
    fi
}

mount_boot_partition() {
    local boot_partition
    boot_partition=$(get_kernel_param "bootpart")

    # Remove the /dev/ prefix if present
    boot_partition=${boot_partition#/dev/}

    # Wait for the boot partition to be available, with a timeout of 10 seconds
    local boot_partition_device="/dev/$boot_partition"
    local timeout=10
    while [ ! -e "$boot_partition_device" ] && [ $timeout -gt 0 ]; do
        echo_kmsg "Waiting for $boot_partition_device to be available..."
        sleep 1
        timeout=$((timeout - 1))
    done

    if [ -e "$boot_partition_device" ]; then
        mount "$boot_partition_device" /sysroot/boot
    else
        echo_kmsg "Device $boot_partition_device not available after 10 seconds, cannot mount boot partition."
    fi
}

# --- Root by reference: rootfs=UUID=... | PARTUUID=... | LABEL=... ---------
#
# The same image boots from a USB disk, the microSD card or the eMMC, where
# the userdata partition holds the whole disk image (partition table
# included) and only kpartx exposes its partitions. The root is looked for
# in the order U-Boot boots in (USB, microSD, eMMC), so when one image is
# written to two of them, the copy that was booted is the one that runs.
# SYSFS and DEVDIR only change for tests.
SYSFS="${SYSFS:-/sys}"
DEVDIR="${DEVDIR:-/dev}"

# is_reference <value>: a UUID=, PARTUUID= or LABEL= reference
is_reference() {
	case "$1" in
	UUID=?*|PARTUUID=?*|LABEL=?*) return 0 ;;
	esac
	return 1
}

# media_class <block device name>: usb, sd, emmc or other
media_class() {
	local path disk
	path=$(readlink -f "$SYSFS/class/block/$1")
	case "$path" in
	*/usb[0-9]*/*) echo usb; return ;;
	esac
	case "$1" in
	mmcblk*)
		disk=$(parent_disk "$1")
		if [ "$(cat "$SYSFS/class/block/$disk/device/type" 2>/dev/null)" = SD ]; then
			echo sd
		else
			echo emmc
		fi
		;;
	*) echo other ;;
	esac
}

# parent_disk <block device name>: the disk of a partition, else the name
parent_disk() {
	if [ -e "$SYSFS/class/block/$1/partition" ]; then
		basename "$(dirname "$(readlink -f "$SYSFS/class/block/$1")")"
	else
		echo "$1"
	fi
}

# media_devices <class>: the partitions of the disks of one class, and those
# disks themselves when they have no partitions (a filesystem on a bare
# disk). eMMC boot and RPMB areas are left out.
media_devices() {
	local class="$1" b name
	for b in "$SYSFS"/class/block/*; do
		name=${b##*/}
		case "$name" in
		loop*|ram*|dm-*|zram*|mmcblk*boot*|mmcblk*rpmb) continue ;;
		esac
		[ "$(media_class "$name")" = "$class" ] || continue
		if [ -e "$b/partition" ]; then
			echo "$name"
		elif ! ls -d "$b/$name"* >/dev/null 2>&1; then
			echo "$name"
		fi
	done
}

# userdata_partition: the eMMC partition named userdata
userdata_partition() {
	grep -l '^PARTNAME=userdata$' "$SYSFS"/class/block/*/uevent 2>/dev/null |
		head -n 1 | xargs -r dirname | xargs -r basename
}

# map_userdata_image: expose the partitions of the image in userdata
# (/dev/mapper/<userdata>pN); nothing when userdata holds no partition table
map_userdata_image() {
	local ud
	ud=$(userdata_partition)
	[ -n "$ud" ] || return 0
	ls "$DEVDIR/mapper/${ud}p"* >/dev/null 2>&1 && return 0
	kpartx -asf "$DEVDIR/$ud" >/dev/null 2>&1
}

# mapped_devices: the partitions of the image in userdata
mapped_devices() {
	local ud dev
	ud=$(userdata_partition)
	[ -n "$ud" ] || return 0
	for dev in "$DEVDIR/mapper/${ud}p"*; do
		[ -e "$dev" ] && echo "mapper/${dev##*/}"
	done
}

# has_reference <device path> <reference>
has_reference() {
	local key="${2%%=*}" want="${2#*=}" got
	got=$(blkid -o value -s "$key" "$1" 2>/dev/null)
	[ -n "$got" ] || return 1
	if [ "$key" = LABEL ]; then
		[ "$got" = "$want" ]
	else
		[ "$(echo "$got" | tr 'A-F' 'a-f')" = "$(echo "$want" | tr 'A-F' 'a-f')" ]
	fi
}

# siblings <device name>: the other partitions of the same disk or image
siblings() {
	local name="$1" base n dev
	case "$name" in
	mapper/*)
		base=${name#mapper/}
		n=${base##*p}
		base=${base%p"$n"}
		for dev in "$DEVDIR/mapper/${base}p"*; do
			[ -e "$dev" ] && echo "mapper/${dev##*/}"
		done
		;;
	*)
		base=$(parent_disk "$name")
		for dev in "$SYSFS/class/block/$base/$base"*; do
			[ -e "$dev/partition" ] && echo "${dev##*/}"
		done
		;;
	esac
}

# find_reference <reference> [<device name>]: print the name (relative to
# DEVDIR) of the first device holding <reference>, the partitions of the
# second argument's disk first, then USB, microSD, eMMC and the image in
# userdata
find_reference() {
	local ref="$1" near="${2:-}" class dev
	if [ -n "$near" ]; then
		for dev in $(siblings "$near"); do
			has_reference "$DEVDIR/$dev" "$ref" && { echo "$dev"; return 0; }
		done
	fi
	for class in usb sd emmc; do
		for dev in $(media_devices "$class"); do
			has_reference "$DEVDIR/$dev" "$ref" && { echo "$dev"; return 0; }
		done
	done
	for dev in $(mapped_devices); do
		has_reference "$DEVDIR/$dev" "$ref" && { echo "$dev"; return 0; }
	done
	return 1
}

# usb_storage_settled: every USB mass storage interface has its disk
usb_storage_settled() {
	local intf
	for intf in "$SYSFS"/bus/usb/drivers/usb-storage/*:*; do
		[ -e "$intf" ] || continue
		ls -d "$intf"/host*/target*/*/block/* >/dev/null 2>&1 || return 1
	done
	return 0
}

# wait_for_reference <reference>: find_reference, waiting up to rootwait=
# seconds (default 15) for the device to appear. A USB disk still being set
# up is waited for even once another device matched: with the same image on
# both, it is the one U-Boot booted.
wait_for_reference() {
	local ref="$1" wait i=0 dev
	wait=$(get_kernel_param rootwait)
	case "$wait" in
	''|*[!0-9]*) wait=15 ;;
	esac
	while :; do
		map_userdata_image
		if usb_storage_settled || [ "$i" -ge "$wait" ]; then
			dev=$(find_reference "$ref") && { echo "$dev"; return 0; }
		fi
		[ "$i" -ge "$wait" ] && return 1
		sleep 1
		i=$((i + 1))
	done
}

# grow_root_partition <device name>: with resize_rootfs=1, extend the root
# partition to the end of its disk when it is removable media (USB, microSD)
# or the image in userdata. The eMMC's own partitions are never changed.
# Prints the root's device name, which kpartx may have recreated.
grow_root_partition() {
	local name="$1" base n disk
	if [ "$(get_kernel_param resize_rootfs)" != 1 ]; then
		echo "$name"
		return 0
	fi
	case "$name" in
	mapper/*)
		base=${name#mapper/}
		n=${base##*p}
		base=${base%p"$n"}
		disk="$DEVDIR/$base"
		if has_unallocated_space "$disk"; then
			echo_kmsg "Growing partition $n of the image in $base"
			kpartx -d "$disk" >/dev/null 2>&1
			parted -f -s "$disk" resizepart "$n" 100% >/dev/null 2>&1
			sleep 1
			kpartx -asf "$disk" >/dev/null 2>&1
			sleep 1
		fi
		;;
	*)
		case "$(media_class "$name")" in
		usb|sd) ;;
		*) echo "$name"; return 0 ;;
		esac
		[ -e "$SYSFS/class/block/$name/partition" ] || { echo "$name"; return 0; }
		n=$(cat "$SYSFS/class/block/$name/partition")
		disk="$DEVDIR/$(parent_disk "$name")"
		if has_unallocated_space "$disk"; then
			echo_kmsg "Growing partition $n of $disk"
			parted -f -s "$disk" resizepart "$n" 100% >/dev/null 2>&1
			sleep 1
		fi
		;;
	esac
	echo "$name"
}

# mount_root_by_reference: find the root and the boot partition named by
# rootfs= and bootpart= references, grow the root to its disk with
# resize_rootfs=1, and mount both
mount_root_by_reference() {
	local ref root boot
	ref=$(get_kernel_param rootfs)
	modprobe -a -q usb-storage uas 2>/dev/null
	echo_kmsg "Looking for the root filesystem $ref"
	if ! root=$(wait_for_reference "$ref"); then
		echo_kmsg "No device holds $ref"
		return 1
	fi
	echo_kmsg "Root filesystem: $DEVDIR/$root ($(media_class "$(parent_disk "${root#mapper/}")" 2>/dev/null))"
	root=$(grow_root_partition "$root")
	mount "$DEVDIR/$root" /sysroot || return 1
	# An ext4 root grows online once the partition did.
	[ "$(get_kernel_param resize_rootfs)" = 1 ] && resize2fs "$DEVDIR/$root" >/dev/null 2>&1

	ref=$(get_kernel_param bootpart)
	if is_reference "$ref"; then
		if boot=$(find_reference "$ref" "$root"); then
			mount "$DEVDIR/$boot" /sysroot/boot
		else
			echo_kmsg "No device holds $ref, /boot not mounted"
		fi
	elif [ -n "$ref" ]; then
		mount_boot_partition
	fi
}

# --- Machine ID of the board -----------------------------------------------
#
# Every board gets its own machine ID, derived from its serial number: the
# same across reinstalls, and different between boards flashed from one
# image (which would otherwise share it, and with it a DHCP client ID).
SYSROOT="${SYSROOT:-/sysroot}"

# board_serial: the SoC serial number when the kernel has it (socinfo), else
# the serial number the bootloader put in the device tree (on the Fairphone
# 2, whose SoC info has none, the one Android and fastboot report)
board_serial() {
	local s
	s=$(cat "$SYSFS/devices/soc0/serial_number" 2>/dev/null)
	case "$s" in
	''|0) s=$({ tr -d '\000' < "$SYSFS/firmware/devicetree/base/serial-number"; } 2>/dev/null) ;;
	esac
	case "$s" in
	''|0) return 1 ;;
	esac
	echo "$s"
}

# machine_id_for <serial>: a machine ID for that serial number, in the
# version 4 UUID format systemd generates
machine_id_for() {
	local h v
	h=$(printf 'citronics-machine-id:%s' "$1" | sha256sum | cut -c1-32)
	v=$(printf '%x' $(( (0x$(echo "$h" | cut -c17) & 3) | 8 )))
	echo "$(echo "$h" | cut -c1-12)4$(echo "$h" | cut -c14-16)$v$(echo "$h" | cut -c18-32)"
}

# set_machine_id: write the board's machine ID to the mounted root (and to
# D-Bus' copy, when that is a file of its own rather than a link to it)
set_machine_id() {
	local serial id
	serial=$(board_serial) || return 0
	id=$(machine_id_for "$serial")
	[ -d "$SYSROOT/etc" ] || return 0
	if [ "$(cat "$SYSROOT/etc/machine-id" 2>/dev/null)" != "$id" ]; then
		echo "$id" > "$SYSROOT/etc/machine-id"
		echo_kmsg "Machine ID $id, from the serial number $serial"
	fi
	if [ -f "$SYSROOT/var/lib/dbus/machine-id" ] && [ ! -L "$SYSROOT/var/lib/dbus/machine-id" ] &&
	   [ "$(cat "$SYSROOT/var/lib/dbus/machine-id")" != "$id" ]; then
		echo "$id" > "$SYSROOT/var/lib/dbus/machine-id"
	fi
}
