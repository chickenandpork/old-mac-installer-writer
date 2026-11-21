#!/usr/bin/env bash
# Build a bootable Ubuntu Server ISO with a Radeon-safe kernel argument,
# then optionally write it to a user-selected USB device.
# Works with macOS or Linux userspace tools plus xorriso and Perl.

set -eu

SCRIPT_NAME=$(basename "$0")
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
XORRISO=${XORRISO:-xorriso}
ZSTD=${ZSTD:-zstd}
XORRISO_URL=${XORRISO_URL:-}

case "${1:-}" in
  --xorriso-tool=*)
    XORRISO=${1#--xorriso-tool=}
    shift
    ;;
esac

if [ "$XORRISO" = xorriso ] && [ -n "${RUNFILES_DIR:-}" ] && [ -d "$RUNFILES_DIR" ]; then
  RUNFILES_XORRISO=$(find "$RUNFILES_DIR" -type f -name xorriso -perm -111 -print -quit 2>/dev/null || true)
  if [ -n "$RUNFILES_XORRISO" ]; then
    XORRISO="$RUNFILES_XORRISO"
  fi
fi

case "${1:-}" in
  --zstd-tool=*)
    ZSTD=${1#--zstd-tool=}
    shift
    ;;
esac

MODESET_ARG=${3:-${MODESET_ARG:-nomodeset}}
ISO=${1:-}
OUTPUT=${2:-}
DOWNLOAD_ISO=false

if [ "$ISO" = "-" ]; then
  DOWNLOAD_ISO=true
fi

if [ -z "$ISO" ] || [ -z "$OUTPUT" ]; then
  printf 'Usage: %s INPUT.iso OUTPUT.iso [kernel-argument]\n' "$SCRIPT_NAME" >&2
  printf 'Use INPUT.iso=- to download an explicitly supplied ISO URL.\n' >&2
  printf 'Example: %s ubuntu-26.04-live-server-amd64.iso ubuntu-26.04-imac11-1.iso\n' "$SCRIPT_NAME" >&2
  printf 'Set MODESET_ARG=radeon.modeset=0 to try the Radeon-specific variant.\n' >&2
  exit 2
fi

case "$MODESET_ARG" in
  nomodeset|radeon.modeset=0) ;;
  *) printf 'Refusing unexpected kernel argument: %s\n' "$MODESET_ARG" >&2; exit 2 ;;
esac

if [ -x "$XORRISO" ]; then
  XORRISO=$(CDPATH= cd -- "$(dirname -- "$XORRISO")" && pwd)/$(basename "$XORRISO")
elif command -v "$XORRISO" >/dev/null 2>&1; then
  XORRISO=$(command -v "$XORRISO")
elif [ -x "$SCRIPT_DIR/xorriso" ]; then
  XORRISO="$SCRIPT_DIR/xorriso"
else
  command -v curl >/dev/null 2>&1 || {
    printf 'xorriso is not on PATH or beside the script, and curl is missing.\n' >&2
    exit 1
  }
  command -v tar >/dev/null 2>&1 || {
    printf 'xorriso is not on PATH or beside the script, and tar is missing.\n' >&2
    exit 1
  }
  if [ -z "$XORRISO_URL" ]; then
    case "$(uname -s)" in
      Darwin)
        DARWIN_MAJOR=$(uname -r | awk -F. '{print $1}')
        MACPORTS_ARCH=$(uname -m)
        printf 'Selecting MacPorts xorriso binary for Darwin %s / %s.\n' "$DARWIN_MAJOR" "$MACPORTS_ARCH"
        case "$MACPORTS_ARCH" in
          x86_64|arm64) ;;
          *) printf 'Unsupported macOS CPU architecture for automatic xorriso download: %s\n' "$MACPORTS_ARCH" >&2; exit 1 ;;
        esac
        XORRISO_URL="https://packages.macports.org/xorriso/xorriso-1.5.8.pl02_0.darwin_${DARWIN_MAJOR}.${MACPORTS_ARCH}.tbz2"
        printf 'xorriso URL: %s\n' "$XORRISO_URL"
        ;;
      *)
        printf 'No xorriso executable found on PATH or in:\n  %s/xorriso\n' "$SCRIPT_DIR" >&2
        printf 'Paste a URL for a platform/architecture-matched xorriso binary.\n' >&2
        printf 'xorriso binary URL: '
        IFS= read -r XORRISO_URL
        ;;
    esac
  fi
  case "$XORRISO_URL" in
    https://*|http://*) ;;
    *) printf 'Refusing xorriso URL without http:// or https://: %s\n' "$XORRISO_URL" >&2; exit 1 ;;
  esac
  case "$XORRISO_URL" in
    *.tbz2)
      printf 'Downloading xorriso package: %s\n' "$XORRISO_URL"
      rm -rf "$SCRIPT_DIR/.xorriso-download"
      mkdir -p "$SCRIPT_DIR/.xorriso-download"
      curl -fL --progress-bar --retry 3 --output "$SCRIPT_DIR/.xorriso-download/xorriso.tbz2" "$XORRISO_URL"
      tar -xjf "$SCRIPT_DIR/.xorriso-download/xorriso.tbz2" -C "$SCRIPT_DIR/.xorriso-download"
      FOUND_XORRISO="$SCRIPT_DIR/.xorriso-download/opt/local/bin/xorriso"
      [ -x "$FOUND_XORRISO" ] || {
        printf 'Downloaded package did not contain opt/local/bin/xorriso.\n' >&2
        exit 1
      }
      cp "$FOUND_XORRISO" "$SCRIPT_DIR/xorriso.download"
      ;;
    *)
      printf 'Downloading xorriso binary: %s\n' "$XORRISO_URL"
      curl -fL --progress-bar --retry 3 --output "$SCRIPT_DIR/xorriso.download" "$XORRISO_URL"
      ;;
  esac
  chmod 755 "$SCRIPT_DIR/xorriso.download"
  if ! "$SCRIPT_DIR/xorriso.download" --version >/dev/null 2>&1; then
    printf 'Downloaded xorriso cannot execute on this host.\n' >&2
    printf 'The archive or its runtime libraries may not match this OS/architecture.\n' >&2
    rm -f "$SCRIPT_DIR/xorriso.download"
    exit 1
  fi
  mv "$SCRIPT_DIR/xorriso.download" "$SCRIPT_DIR/xorriso"
  XORRISO="$SCRIPT_DIR/xorriso"
fi

if [ -x "$ZSTD" ]; then
  ZSTD=$(CDPATH= cd -- "$(dirname -- "$ZSTD")" && pwd)/$(basename "$ZSTD")
elif command -v "$ZSTD" >/dev/null 2>&1; then
  ZSTD=$(command -v "$ZSTD")
else
  printf 'zstd is required to patch the Casper initramfs.\n' >&2
  exit 1
fi

for tool in perl dd diff; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'Missing required tool: %s\n' "$tool" >&2
    exit 1
  }
done

if [ "$DOWNLOAD_ISO" = true ]; then
  command -v curl >/dev/null 2>&1 || {
    printf 'Downloading with ISO=- requires curl.\n' >&2
    exit 1
  }
fi

case "$(uname -s)" in
  Darwin)
    PLATFORM=mac
    command -v diskutil >/dev/null 2>&1 || { printf 'Missing diskutil\n' >&2; exit 1; }
    DD_BS=4m
    ;;
  Linux)
    PLATFORM=linux
    command -v lsblk >/dev/null 2>&1 || { printf 'Missing lsblk\n' >&2; exit 1; }
    DD_BS=4M
    ;;
  *)
    printf 'Unsupported host OS: %s\n' "$(uname -s)" >&2
    exit 1
    ;;
esac

if [ "$DOWNLOAD_ISO" = false ]; then
  case "$ISO" in
    /*) ;;
    *) ISO=$PWD/$ISO ;;
  esac
fi
case "$OUTPUT" in
  /*) ;;
  *) OUTPUT=$PWD/$OUTPUT ;;
esac

if [ "$DOWNLOAD_ISO" = false ]; then
  [ -f "$ISO" ] || { printf 'Input ISO does not exist: %s\n' "$ISO" >&2; exit 1; }
fi
[ "$ISO" != "$OUTPUT" ] || { printf 'Input and output ISO paths must differ.\n' >&2; exit 1; }

if command -v sha256sum >/dev/null 2>&1; then
  sha256() { sha256sum "$1"; }
elif command -v shasum >/dev/null 2>&1; then
  sha256() { shasum -a 256 "$1"; }
else
  printf 'Missing sha256sum or shasum\n' >&2
  exit 1
fi

LOG=${OUTPUT}.build.log
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ubuntu-imac11-1.XXXXXX")
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT HUP INT TERM

# Keep a durable transcript beside the generated ISO.
exec > >(tee -a "$LOG") 2>&1

printf '== Ubuntu iMac11,1 ISO builder ==\n'
printf 'Host: %s (%s)\n' "$(uname -a)" "$PLATFORM"
printf 'Input: %s\nOutput: %s\nKernel argument: %s\nLog: %s\n\n' "$ISO" "$OUTPUT" "$MODESET_ARG" "$LOG"

if [ "$DOWNLOAD_ISO" = true ]; then
  printf 'ISO argument is "-": download an explicitly selected ISO.\n'
  printf 'Paste the complete official ISO URL (HTTPS preferred): '
  IFS= read -r ISO_URL
  case "$ISO_URL" in
    https://*|http://*) ;;
    *) printf 'Refusing URL without http:// or https://: %s\n' "$ISO_URL" >&2; exit 1 ;;
  esac

  ISO="$WORK/downloaded.iso"
  printf 'Downloading selected image to: %s\n' "$ISO"
  curl -fL --progress-bar --retry 3 --output "$ISO" "$ISO_URL"
  [ -s "$ISO" ] || { printf 'Downloaded file is empty.\n' >&2; exit 1; }

  printf 'Enter the expected SHA-256, or press Return to skip verification: '
  IFS= read -r EXPECTED_SHA256
  if [ -n "$EXPECTED_SHA256" ]; then
    ACTUAL_SHA256=$(sha256 "$ISO" | awk '{print $1}')
    if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
      printf 'SHA-256 mismatch!\nExpected: %s\nActual:   %s\n' "$EXPECTED_SHA256" "$ACTUAL_SHA256" >&2
      exit 1
    fi
    printf 'SHA-256 verified.\n'
  fi
fi

printf 'Input SHA-256:\n'
sha256 "$ISO"

printf '\n== Inspecting original ISO boot metadata ==\n'
"$XORRISO" -indev "$ISO" -report_el_torito plain

mkdir -p "$WORK/boot/grub"
printf '\n== Extracting GRUB configuration ==\n'
"$XORRISO" -osirrox on -indev "$ISO" -cpx /boot/grub/grub.cfg "$WORK/boot/grub/"
[ -s "$WORK/boot/grub/grub.cfg" ] || { printf 'Could not extract /boot/grub/grub.cfg\n' >&2; exit 1; }
cp "$WORK/boot/grub/grub.cfg" "$WORK/grub.cfg.original"

printf '\n== GRUB linux lines before patch ==\n'
perl -ne 'print "$.:$_" if /^\s*linux(?:efi)?\b/' "$WORK/boot/grub/grub.cfg"

perl -pi -e '
  if (/^\s*linux(?:efi)?\b/ && !/\bnomodeset\b/) {
    if (!s/\s+---/ nomodeset ---/) { s/\s*$/ nomodeset/; }
  }
' "$WORK/boot/grub/grub.cfg"
if cmp -s "$WORK/grub.cfg.original" "$WORK/boot/grub/grub.cfg"; then
  printf 'No GRUB lines changed; refusing to build an unmodified image.\n' >&2
  exit 1
fi

# Replace nomodeset with the selected argument when the Radeon-specific mode is requested.
if [ "$MODESET_ARG" = radeon.modeset=0 ]; then
  perl -pi -e 's/\bnomodeset\b/radeon.modeset=0/g' "$WORK/boot/grub/grub.cfg"
fi

printf '\n== Extracting and patching Casper initramfs ==\n'
mkdir -p "$WORK/casper"
"$XORRISO" -osirrox on -indev "$ISO" -cpx /casper/initrd "$WORK/casper/"
CASPER_PATCHER="$SCRIPT_DIR/patch-casper-initrd.sh"
"$CASPER_PATCHER" "$ZSTD" "$WORK/casper/initrd" "$WORK/casper/initrd.patched"

printf '\n== GRUB linux lines after patch ==\n'
perl -ne 'print "$.:$_" if /^\s*linux(?:efi)?\b/' "$WORK/boot/grub/grub.cfg"
printf '\nPatched GRUB SHA-256:\n'
sha256 "$WORK/boot/grub/grub.cfg"

printf '\n== Rebuilding ISO, replaying original BIOS/UEFI boot metadata ==\n'
rm -f "$OUTPUT"
"$XORRISO" \
  -indev "$ISO" \
  -outdev "$OUTPUT" \
  -map "$WORK/boot/grub/grub.cfg" /boot/grub/grub.cfg \
  -map "$WORK/casper/initrd.patched" /casper/initrd \
  -boot_image any replay \
  -commit \
  -end

[ -s "$OUTPUT" ] || { printf 'xorriso did not create the output ISO.\n' >&2; exit 1; }
printf '\nOutput SHA-256:\n'
OUTPUT_SHA256=$(sha256 "$OUTPUT" | awk '{print $1}')
printf '%s  %s\n' "$OUTPUT_SHA256" "$OUTPUT"
printf '\n== Verifying rebuilt ISO boot metadata ==\n'
"$XORRISO" -indev "$OUTPUT" -report_el_torito plain
printf '\n== Verifying patched GRUB inside rebuilt ISO ==\n'
"$XORRISO" -osirrox on -indev "$OUTPUT" -cpx /boot/grub/grub.cfg "$WORK/"
perl -ne 'print "$.:$_" if /^\s*linux(?:efi)?\b/' "$WORK/grub.cfg"

snapshot_devices() {
  if [ "$PLATFORM" = mac ]; then
    diskutil list
  else
    lsblk -e 7 -o NAME,PATH,TYPE,SIZE,MODEL,TRAN,RM,MOUNTPOINTS
  fi
}

device_info() {
  if [ "$PLATFORM" = mac ]; then
    diskutil info "$1" || true
    diskutil list "$1" || true
  else
    lsblk -e 7 -o NAME,PATH,TYPE,SIZE,MODEL,TRAN,RM,MOUNTPOINTS "$1" || true
  fi
}

hash_text() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  else
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  fi
}

file_size() {
  if [ "$PLATFORM" = mac ]; then
    stat -f %z "$1"
  else
    stat -c %s "$1"
  fi
}

plist_value() {
  printf '%s' "$1" | plutil -extract "$2" raw -o - - 2>/dev/null || true
}

device_identity() {
  local device="$1" info serial wwn size
  if [ "$PLATFORM" = mac ]; then
    info=$(diskutil info -plist "$device" 2>/dev/null) || return 1
    serial=$(plist_value "$info" SerialNumber)
    size=$(plist_value "$info" TotalSize)
    [ -n "$serial" ] || return 1
    [ -n "$size" ] || return 1
    printf 'serial=%s|size=%s\n' "$serial" "$size"
  else
    info=$(udevadm info --query=property --name "$device" 2>/dev/null) || return 1
    serial=$(printf '%s\n' "$info" | awk -F= '$1 == "ID_SERIAL_SHORT" { print substr($0, index($0, "=") + 1); exit }')
    wwn=$(printf '%s\n' "$info" | awk -F= '$1 == "ID_WWN" { print substr($0, index($0, "=") + 1); exit }')
    size=$(lsblk -dnbo SIZE "$device" 2>/dev/null || true)
    [ -n "$serial" ] || [ -n "$wwn" ] || return 1
    [ -n "$size" ] || return 1
    printf 'serial=%s|wwn=%s|size=%s\n' "$serial" "$wwn" "$size"
  fi
}

candidate_devices() {
  if [ "$PLATFORM" = mac ]; then
    diskutil list external physical | awk '/^\/dev\/disk[0-9]+ / { print $1 }'
  else
    lsblk -dnpo NAME,TYPE | awk '$2 == "disk" { print $1 }'
  fi
}

receipt_value() {
  awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$2"
}

if [ "$PLATFORM" = mac ]; then
  cache_root="${HOME}/Library/Caches/ubuntu-imac11-1"
else
  cache_root="${XDG_CACHE_HOME:-${HOME}/.cache}/ubuntu-imac11-1"
fi

find_cached_device() {
  local receipt candidate identity token match count output_sha
  match=
  count=0
  [ -d "$cache_root" ] || return 1
  for receipt in "$cache_root"/*.receipt; do
    [ -f "$receipt" ] || continue
    output_sha=$(receipt_value image_sha256 "$receipt")
    [ "$output_sha" = "$OUTPUT_SHA256" ] || continue
    token=$(receipt_value identity_token "$receipt")
    [ -n "$token" ] || continue
    while IFS= read -r candidate; do
      identity=$(device_identity "$candidate") || continue
      if [ "$(hash_text "$identity")" = "$token" ]; then
        match="$candidate"
        count=$((count + 1))
      fi
    done < <(candidate_devices)
  done
  [ "$count" -eq 1 ] || return 1
  CACHED_DEVICE="$match"
  return 0
}

save_write_receipt() {
  local identity token receipt_tmp
  identity=$(device_identity "$1") || {
    printf 'USB write completed, but no stable serial/WWN was available; receipt not cached.\n' >&2
    return 0
  }
  token=$(hash_text "$identity")
  mkdir -p "$cache_root"
  chmod 700 "$cache_root"
  receipt_tmp=$(mktemp "$cache_root/.receipt.XXXXXX")
  umask 077
  {
    printf 'version=1\n'
    printf 'identity_token=%s\n' "$token"
    printf 'image_sha256=%s\n' "$OUTPUT_SHA256"
    printf 'image_size=%s\n' "$(file_size "$OUTPUT")"
    printf 'device=%s\n' "$1"
    printf 'written_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$receipt_tmp"
  mv "$receipt_tmp" "$cache_root/$token.receipt"
  printf 'Cached USB write receipt: %s\n' "$cache_root/$token.receipt"
}

printf '\n== USB selection ==\n'
CACHE_HIT=false
if find_cached_device; then
  DEVICE="$CACHED_DEVICE"
  CACHE_HIT=true
  printf 'Cached receipt matches this image and attached device: %s\n' "$DEVICE"
else
  printf 'Insert the destination USB stick now, then press Return.\n'
  IFS= read -r _
  BEFORE="$WORK/devices.before"
  AFTER="$WORK/devices.after"
  snapshot_devices > "$BEFORE"
  printf 'Baseline device snapshot saved: %s\n' "$BEFORE"
  printf 'If you have not inserted the USB yet, insert it now, then press Return.\n'
  IFS= read -r _
  snapshot_devices > "$AFTER"
  printf '\n== Device diff: before vs after ==\n'
  diff -u "$BEFORE" "$AFTER" || true
  printf '\nFull after-insertion device listing:\n'
  cat "$AFTER"
  printf '\nEnter the whole destination device path (not a partition).\n'
  printf 'macOS examples: /dev/disk4 or /dev/rdisk4\nLinux examples: /dev/sdb or /dev/nvme1n1\n'
  printf 'Device: '
  IFS= read -r DEVICE
fi

case "$DEVICE" in
  /dev/*) ;;
  *) printf 'Refusing non-device path: %s\n' "$DEVICE" >&2; exit 1 ;;
esac

if [ "$PLATFORM" = mac ]; then
  DISK_DEVICE=${DEVICE#/dev/r}
  DISK_DEVICE=/dev/$DISK_DEVICE
  case "$DISK_DEVICE" in
    /dev/disk[0-9]*) ;;
    *) printf 'Refusing non-whole macOS disk: %s\n' "$DEVICE" >&2; exit 1 ;;
  esac
else
  DISK_DEVICE=$DEVICE
  DEVICE_TYPE=$(lsblk -dn -o TYPE "$DISK_DEVICE" 2>/dev/null || true)
  [ "$DEVICE_TYPE" = disk ] || {
    printf 'Refusing device whose lsblk TYPE is not disk: %s (%s)\n' "$DEVICE" "$DEVICE_TYPE" >&2
    exit 1
  }
fi

printf '\n== Selected device diagnostics ==\n'
device_info "$DISK_DEVICE"
if [ "$CACHE_HIT" = true ]; then
  printf '\nVerified recent write receipt matches %s and this ISO.\n' "$DISK_DEVICE"
  printf 'Reuse this device and overwrite it? [Y/n]: '
  IFS= read -r CONFIRM
  case "$CONFIRM" in
    ""|y|Y|yes|YES) ;;
    *) printf 'USB was not changed.\n'; exit 0 ;;
  esac
else
  printf '\nThe next operation will ERASE this entire device:\n  %s\n' "$DISK_DEVICE"
  printf 'Type exactly ERASE-%s to continue: ' "$(basename "$DISK_DEVICE")"
  IFS= read -r CONFIRM
  [ "$CONFIRM" = "ERASE-$(basename "$DISK_DEVICE")" ] || {
    printf 'Confirmation did not match; USB was not changed.\n'
    exit 0
  }
fi

if [ "$PLATFORM" = mac ]; then
  sudo diskutil unmountDisk "$DISK_DEVICE"
  WRITE_DEVICE=/dev/r$(basename "$DISK_DEVICE")
else
  WRITE_DEVICE=$DISK_DEVICE
  lsblk -lnpo NAME "$DISK_DEVICE" | tail -n +2 | while IFS= read -r PARTITION; do
    sudo umount "$PARTITION" 2>/dev/null || true
  done
fi

printf '\n== Writing ISO to USB ==\n'
printf 'dd target: %s\n' "$WRITE_DEVICE"
sudo dd if="$OUTPUT" of="$WRITE_DEVICE" bs="$DD_BS" status=progress conv=fsync
sync
save_write_receipt "$DISK_DEVICE"

if [ "$PLATFORM" = mac ]; then
  diskutil eject "$DISK_DEVICE"
fi

printf '\n== Completed ==\n'
printf 'Bootable image: %s\n' "$OUTPUT"
printf 'SHA-256: '; sha256 "$OUTPUT"
printf 'Diagnostic log: %s\n' "$LOG"
printf 'The USB was written and, where supported, ejected.\n'
