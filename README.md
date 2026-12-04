# Citronics Initramfs

Custom initramfs package for Debian and Ubuntu on the Fairphone 2 and Fairphone 3 (Citronics Lime) boards. The Citronics Buildroot images build the same initramfs. Installs all the necessary files for initramfs-tools to work on the target system.

## FP3 Support

Supports both FP2 (armhf) and FP3 (arm64). The package is architecture-independent (`all`) and relies on `initramfs-tools` hooks to copy board-specific files (DTBs, overlays, telnetd) at `update-initramfs` time.

## Prerequisites

- `dpkg-deb` (available on any Debian/Ubuntu system)
- `gh` CLI (for publishing releases)

## Building

On a tagged commit, `./build.sh` produces `citronics-initramfs-<version>.deb`; on another commit the version comes from `git describe`.

The init is tested without a device: `sh tests/test-find-root.sh` (root search) and `sh tests/test-machine-id.sh` (machine ID).

## Releasing

Releases are automatic: a push to `main` that changes `initramfs/`, `build.sh` or `release.sh` tags the next build (`v1.1.2.8` → `v1.1.2.9`), publishes the `.deb` as a GitHub release and asks [deb-packages](https://github.com/Citronics/deb-packages) to update the APT repository. To start a new series, push a tag above the latest one (`v1.1.3`, or `v1.1.3-rc1` for a prerelease) and run the `build-release` workflow; a lower tag would never reach devices.

Installing or upgrading the package, and installing a kernel package, runs its kernel hooks: the kernel, a checked initramfs and the board's device tree (phone or carrier board, told apart by the battery) are copied to `/boot`, and the kernel installed last is the one that boots.

## Kernel command line params

This initramfs uses several command line params to shape its behaviour.

| Param | Usage |
| --- | --- |
| `rootfs=` | The root filesystem. `UUID=…`, `PARTUUID=…` or `LABEL=…` finds it wherever the image was written: a USB disk, the microSD card, or the eMMC, where the `userdata` partition holds the whole disk image and kpartx maps its partitions. They are searched in the order U-Boot boots in (USB, microSD, eMMC), so with the same image on two of them, the copy that was booted runs. A device path, `/dev/mmcblkXpYpZ` (subpartition Z of the image in eMMC partition Y), names the image in an eMMC partition only. |
| `bootpart=` | The boot partition, mounted on `/boot`, in the same forms as `rootfs=`. A `UUID=`-style reference is looked for on the root's disk first, and needs a `UUID=`-style `rootfs=`: with a device path `rootfs=`, `bootpart=` is a device path too. |
| `debug_console=1` | Skip mounting partitions and go straight to a shell on the console. |
| `resize_rootfs=1` | Grow the root partition and filesystem to the end of their disk: a USB disk, a microSD card, or the `userdata` partition holding the image. A root on one of the eMMC's own partitions is never resized. |
| `rootwait=` | Seconds to wait for the root device (default 15) with a `UUID=`-style `rootfs=`. A USB disk still being set up is waited for even when another device already holds the root. |

You can set these in your `extlinux.conf` when creating your buildroot image or when building your Debian/Ubuntu image. They can also be changed after booting by modifying `/boot/extlinux/extlinux.conf`.

## Machine ID

Before handing over to the system, the init writes the board's machine ID to
`/etc/machine-id` (and `/var/lib/dbus/machine-id` when that is a file of its
own). It is derived from the SoC serial number when the kernel's SoC info has
one, else from the serial number the bootloader puts in the device tree: on
the Fairphone 2, whose SoC info has none, the one Android and fastboot report.
A board keeps its machine ID across reinstalls, and boards flashed from the
same image each get their own, so they no longer share a DHCP client ID. A
board without a serial number keeps the machine ID of its root filesystem.

## Links

- [deb-packages](https://github.com/Citronics/deb-packages) — APT repository
- [debos-citronics](https://github.com/Citronics/debos-citronics) — Image build recipes

## Credits

`init`, `functions.sh` and `etc/mdev.conf` under
`initramfs/usr/share/citronics-initramfs/` are derived from the
`postmarketos-initramfs` package of postmarketOS (now nura), GPL-2.0-or-later.
The rest of this repository is GPL-3.0 (see `LICENSE`).
