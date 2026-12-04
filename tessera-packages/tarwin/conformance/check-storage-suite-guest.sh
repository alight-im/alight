#!/bin/sh
# The on-target cases of the Storage suite (section 34.1, section 20): TRFS
# crash consistency under simulated power cuts, the encryption paths and I/O
# QoS, booted in QEMU on aarch64, x64 and rv64 and scored by the adapter.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The CPU-AES path on rv64 needs the scalar AES extensions. A QEMU that models
# them is asked for them; on one that does not, the default processor runs and
# the same cases take the portable cipher. The probe starts a stopped machine:
# a QEMU without the extensions refuses the processor at once, one with them
# waits until the timeout ends it.
if [ -z "${TARWIN_QEMU_RV64_CPU+set}" ]; then
    probe=0
    timeout 3 qemu-system-riscv64 -machine virt -cpu rv64,zkne=on,zknd=on \
        -display none -monitor none -nodefaults -S >/dev/null 2>&1 || probe=$?
    if [ "$probe" -eq 124 ]; then
        TARWIN_QEMU_RV64_CPU=rv64,zkne=on,zknd=on
        export TARWIN_QEMU_RV64_CPU
    fi
fi
exec nice -n 10 sh "$here/guest/run-plan.sh" "storage guest" \
    storage.power-cut storage.encryption storage.qos
