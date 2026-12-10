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

## Kernel updates

`/boot` holds boot sets: a directory `/boot/<kernel version>_<n>/` with a kernel, its initramfs and its device trees, written once and never changed. Installing a kernel package, or upgrading this package (which rebuilds the initramfs), makes a new boot set with `citronics-bootset`, then points `extlinux.conf` at it by replacing the file in one rename. An update that fails or is cut off at any point, by a full `/boot`, an invalid initramfs or a power cut, leaves `extlinux.conf` naming the set that booted before, and apt reports the error. The kernel installed last is the one that boots.

- `extlinux.conf` keeps its labels. Those whose kernel is a boot set, or `/zImage` (the layout of images made before boot sets), follow each update, with `citronics.bootset=<set>` on their command line; other labels are left alone.
- The label `previous` boots the last set known to have booted: `citronics-boot-ok.timer` marks the running set 90 s after boot. At the U-Boot prompt, `setenv pxe_label_override previous; boot` starts it.
- Under the [Citronics U-Boot](https://github.com/Citronics/u-boot) (Fairphone 2), an update is a trial: it sets `upgrade_available=1` in U-Boot's environment (`fw_setenv`), U-Boot counts the boots and after two boots that did not get marked, boots `previous`. Each failed boot ends in a reset, from the arguments added to the managed labels: `panic=10` for a panic, and two watchdogs. The SoC watchdog, which U-Boot starts and the kernel feeds for `watchdog.open_timeout=420` seconds, resets a kernel hung with a CPU running; it barely counts while the CPUs idle. For the other hangs, such as an initramfs that cannot find the root, `softdog.soft_active_on_boot=${upgrade_available}`, which U-Boot expands, arms softdog, which resets 420 s after boot (`softdog.soft_margin=420`). systemd then holds the SoC watchdog and the timer stops softdog. Once booted on `previous`, the set that failed is removed and `previous` becomes the default again (`/var/lib/citronics-initramfs/failed-boot-sets` lists the failures). Under another bootloader, `previous` is chosen by hand.
- The device trees of a set come from the kernel package: those the labels' `fdt` lines name, and for a label with `fdtdir`, the trees U-Boot may load from that directory. On the Fairphone 2, the image has one label, `Fairphone2`, with `fdtdir`: the Citronics U-Boot looks at the hardware at every boot and sets `${fdtfile}` to the phone tree (`qcom-msm8974pro-fairphone-fp2.dtb`) or the carrier board tree (`qcom-msm8974pro-fairphone-fp2-rig.dtb`), so each set holds both, and `check` requires both. Phones that keep their original U-Boot load `qcom/msm8974-fairphone-fp2.dtb` from that directory instead, so each set also holds the phone tree under that name. An arm64 board is never treated as a Fairphone 2. That U-Boot adds `citronics.carrier=limeboard|none citronics.battery=0|1 citronics.display=0|1` to the kernel command line. Booted by it, `citronics-bootset migrate` (run by `citronics-boot-ok.service` once the set is marked, and when this package is configured) replaces the two labels of older images, `postmarketOS` (phone tree) and `lime-rig` (carrier tree), by `Fairphone2`, which boots the set the old default label booted, with the `append` line of `postmarketOS`; it changes nothing under another bootloader, nor once done. Labels added by hand stay.
- Before a kernel package is unpacked, `/boot` is freed of what no label needs, and of the previous set when `/boot` cannot hold three; with still too little room, the install fails before anything changed. A 128 MB `/boot` keeps a previous set; the 50 MB one of images made before 2026-07-22 keeps it only until the next update.
- apt keeps the kernel packages of the default and previous sets (`/etc/apt/apt.conf.d/01citronics-boot-kernels`), and refuses to remove the default one's.
- initramfs-tools' own kernel hook is diverted: the initramfs of a new kernel is generated once, by this package's hook.

`citronics-bootset status` shows the sets and the label layout, `citronics-bootset check` checks what the default label loads. `sh tests/test-bootset.sh` tests the updates without a device, an update killed at each step included.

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
