#!/bin/bash
# Extend an executable copy of tarboot's QEMU UEFI runner and platform
# stand-in build script to x64, without changing the stand-in source or its
# compile line. Both replacements are exact: when tarboot's integration
# changes, this harness stops rather than patching an unknown script.
#
#   extend-x64-platform-standin.sh <copy of the tarboot package>
set -euo pipefail

tarboot=${1:?usage: extend-x64-platform-standin.sh <copy of the tarboot package>}
python3 - "$tarboot/uefi/qemu/run.sh" "$tarboot/uefi/qemu/platform/build.sh" <<'PY'
from pathlib import Path
import sys

def replace_once(path, old, new, description):
    text = path.read_text()
    if old not in text:
        sys.exit("tarboot's " + description + " no longer has the gate this harness extends")
    path.write_text(text.replace(old, new, 1))

replace_once(
    Path(sys.argv[1]),
    '''if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ] && [ "$arch" != aarch64 ]; then
  echo "run.sh: the platform stand-in exists for aarch64 only" >&2
  exit 2
fi
''',
    '''if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ] && [ "$arch" != aarch64 ] && [ "$arch" != x64 ]; then
  echo "run.sh: the platform stand-in exists for aarch64 only" >&2
  exit 2
fi
''',
    "UEFI runner")
replace_once(
    Path(sys.argv[2]),
    '''case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
''',
    '''case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
''',
    "platform stand-in build script")
PY
