#!/usr/bin/env bash
set -eu

ZSTD=$1
INPUT=$2
OUTPUT=$3

WORK=$(mktemp -d "${TMPDIR:-/tmp}/patch-casper-initrd.XXXXXX")
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# The Ubuntu initrd contains several cpio members and compressed firmware;
# the final zstd frame is the main initramfs payload.
payload_offset=$(LC_ALL=C sh -c 'grep -aob "$1" "$2" | tail -1 | cut -d: -f1' _ $'\\x28\\xB5\\x2F\\xFD' "$INPUT")
[ -n "$payload_offset" ] || { printf 'Could not locate main zstd payload in %s\\n' "$INPUT" >&2; exit 1; }

prefix_block_size=1048576
prefix_blocks=$((payload_offset / prefix_block_size))
prefix_remainder=$((payload_offset % prefix_block_size))
dd if="$INPUT" of="$WORK/prefix" bs="$prefix_block_size" count="$prefix_blocks" 2>/dev/null
if [ "$prefix_remainder" -gt 0 ]; then
    dd if="$INPUT" bs="$prefix_block_size" skip="$prefix_blocks" count=1 2>/dev/null |
        head -c "$prefix_remainder" >> "$WORK/prefix"
fi
tail -c +$((payload_offset + 1)) "$INPUT" > "$WORK/payload.zst"
"$ZSTD" -q -d -f "$WORK/payload.zst" -o "$WORK/rootfs.cpio"
mkdir "$WORK/rootfs"
(cd "$WORK/rootfs" && cpio -idm < "$WORK/rootfs.cpio" >/dev/null)

casper="$WORK/rootfs/scripts/casper"
[ -f "$casper" ] || { printf 'Casper script missing from %s\\n' "$INPUT" >&2; exit 1; }

# On older Macs the kernel can boot from USB successfully while the USB mass
# storage device is not auto-bound before casper scans /sys/block.  Likewise,
# the ISO9660 filesystem module may not be available when the scan attempts
# its first mount.  Load both explicitly during initramfs startup.
modules="$WORK/rootfs/conf/modules"
[ -f "$modules" ] || { printf 'Initramfs module list missing from %s\\n' "$INPUT" >&2; exit 1; }
for module in usb-storage isofs; do
    grep -qx "$module" "$modules" || printf '%s\n' "$module" >> "$modules"
done

perl -0pi -e '
s~    parse_cmdline\n~    parse_cmdline

    # Re-enumerate block devices after explicitly loading USB storage.  Some
    # older USB controllers expose the boot medium to firmware/GRUB first and
    # only create the Linux block device after a later udev event.
    modprobe "\$\{MP_QUIET\}" usb-storage || true
    modprobe "\$\{MP_QUIET\}" isofs || true
    udevadm trigger --subsystem-match=block || true
    udevadm settle || true
~s or die "Unexpected casper mountroot source";
s~        if mount -o ro "\$\{target\}" "\$\{mountpoint\}"; then
            if is_casper_path \$mountpoint && matches_uuid \$mountpoint; then
                rc=0
            else
                umount \$mountpoint
            fi
        fi~        loopdev=\$(setup_loop "\$\{target\}" "loop" "/sys/block/loop*")
        if mount -o ro "\$\{loopdev\}" "\$\{mountpoint\}"; then
            if is_casper_path \$mountpoint; then
                rc=0
                echo "CASPER-NET-OK"
            else
                echo "CASPER-NET-NO-CASPER"
                umount \$mountpoint
                losetup -d "\$\{loopdev\}"
            fi
        else
            echo "CASPER-NET-MOUNT"
            losetup -d "\$\{loopdev\}"
        fi~s or die "Unexpected casper do_urlmount source";
s~    # s390x HMC dvd/usb support~    # Some firmware exposes the boot disk without a udev path_id
    # that casper considers "nice".  Probe every remaining block device as a
    # read-only content check; check_dev accepts it only when the mounted
    # filesystem contains a valid casper tree.
    for sysblock in \$(echo /sys/block/* | tr " " "\\n" | egrep -v "/(loop|ram|fd|md)"); do
        for dev in \$(subdevices "\$\{sysblock\}"); do
            if check_dev "\$\{dev\}" "" "" "\$(sys2dev "\$\{sysblock\}")"; then
                return 0
            fi
        done
    done

    # s390x HMC dvd/usb support~s or die "Unexpected casper fallback source";
s~        panic "Unable to find a medium containing a live file system"~        echo "CASPER-LOCAL-NO-MEDIA"
        panic "Unable to find a medium containing a live file system"~s or die "Unexpected casper failure source";
' "$casper"

grep -q 'loopdev=$(setup_loop "${target}" "loop"' "$casper"
grep -q 'udevadm trigger --subsystem-match=block' "$casper"
grep -q 'Probe every remaining block device' "$casper"
grep -q 'CASPER-LOCAL-NO-MEDIA' "$casper"
grep -qx 'usb-storage' "$modules"
grep -qx 'isofs' "$modules"
(cd "$WORK/rootfs" && find . -print | cpio -o -H newc 2>/dev/null) |
    "$ZSTD" -q -T0 -c > "$WORK/payload.new.zst"
cat "$WORK/prefix" "$WORK/payload.new.zst" > "$OUTPUT"

printf 'Patched Casper initrd: %s\n' "$OUTPUT"
