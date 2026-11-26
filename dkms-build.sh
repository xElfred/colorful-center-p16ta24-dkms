#!/bin/sh
# Build clevo_dsm against one kernel.  Called by dkms.conf as:
#   ./dkms-build.sh <kernelver> <kernel_source_dir>
# and usable standalone: ./dkms-build.sh "$(uname -r)"
set -eu

KVER=${1:-$(uname -r)}
KSRC=${2:-/lib/modules/$KVER/build}
[ -d "$KSRC" ] || {
    echo "error: kernel headers not found: $KSRC" >&2
    echo "       install the headers for $KVER first" >&2
    exit 1
}

# Some distros do not ship .config in the headers package.
CFG="$KSRC/.config"
[ -r "$CFG" ] || CFG="/boot/config-$KVER"

if grep -qs '^CONFIG_CC_IS_CLANG=y' "$CFG" 2>/dev/null; then
    exec make -C "$KSRC" M="$PWD" LLVM=1 modules
else
    exec make -C "$KSRC" M="$PWD" modules
fi
