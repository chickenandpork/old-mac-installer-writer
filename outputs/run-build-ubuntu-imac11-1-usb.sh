#!/usr/bin/env bash
set -eu

XORRISO="$1"
ZSTD="$2"
ISO="$3"
shift 3

if [ "${1:-}" = "-" ]; then
  shift
fi

RUNFILES_DIR=${RUNFILES_DIR:-"$0.runfiles"}
SCRIPT="$RUNFILES_DIR/_main/outputs/build-ubuntu-imac11-1-usb.sh"
exec "$SCRIPT" --xorriso-tool="$XORRISO" --zstd-tool="$ZSTD" "$ISO" "$@"
