#!/bin/bash
# Print the firmware directory holding one file: the one QEMU_FIRMWARE names,
# or the first of the directories QEMU itself searches that holds it.
#
#   qemu-firmware.sh <qemu binary> <file>
set -euo pipefail

qemu=${1:?usage: qemu-firmware.sh <qemu binary> <file>}
file=${2:?usage: qemu-firmware.sh <qemu binary> <file>}

if [[ -n ${QEMU_FIRMWARE:-} ]]; then
    [[ -f $QEMU_FIRMWARE/$file ]] && { echo "$QEMU_FIRMWARE"; exit 0; }
    exit 1
fi
while IFS= read -r directory; do
    [[ -f $directory/$file ]] && { echo "$directory"; exit 0; }
done < <("$qemu" -L help 2>/dev/null || true)
exit 1
