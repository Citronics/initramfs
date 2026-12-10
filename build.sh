#!/bin/bash
set -e

PKGNAME="citronics-initramfs"

TAG=$(git describe --tags --exact-match 2>/dev/null) || {
  echo "ERROR: No git tag found on current commit. Create a tag first: git tag v1.0.8" >&2
  exit 1
}
# Map release-candidate tags to Debian pre-release versions:
# v1.1.1-rc1 -> 1.1.1~rc1 (git tags cannot contain '~', but only '~rc'
# sorts BELOW the final 1.1.1 in dpkg version ordering; '-rc1' or 'rc1'
# would sort above it and apt would never upgrade RC -> final).
VERSION=$(echo "${TAG#v}" | sed 's/-rc/~rc/')

CONTROL_FILE="./initramfs/DEBIAN/control"
sed -i "s/^Version: .*/Version: $VERSION/" "$CONTROL_FILE"

# --root-owner-group, or every file keeps the uid/gid of whoever built it (on
# GitHub, the runner's uid 1001). Root runs these files on every kernel upgrade
# (the kernel hooks, citronics-bootset): on a machine where that uid is an
# ordinary user, the user could rewrite what root runs.
dpkg-deb --root-owner-group --build initramfs "$PKGNAME-$VERSION.deb"
echo "Built $PKGNAME-$VERSION.deb"
