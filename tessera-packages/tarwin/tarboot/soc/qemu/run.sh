#!/bin/sh
# Boot tarboot's raw aarch64 payload on QEMU `virt` at EL2, with this harness
# standing in for the SoC boot chain and the factory (see soc_chain.py).
#
#   run.sh <BOOT.TIR> <BOOT.SIG> <trusted UTC seconds> <work directory> [<seconds>]
#
# Prints the serial console. Needs qemu-system-aarch64 (8.2 or later; QEMU
# names another binary), swtpm and python3 on PATH, and the Embedded Swift
# toolchain build.sh uses. TARBOOT_PREBUILT=1 uses the payload already built
# in <work directory>/build instead of building it.
set -eu
archive=${1:?usage: run.sh <BOOT.TIR> <BOOT.SIG> <trusted UTC seconds> <work directory> [<seconds>]}
signature=${2:?}
utc=${3:?}
work=${4:?}
seconds=${5:-120}
here=$(cd "$(dirname "$0")" && pwd)
qemu=${QEMU:-qemu-system-aarch64}
chain="python3 $here/soc_chain.py"
mkdir -p "$work/tpm"
[ "${TARBOOT_PREBUILT:-}" = 1 ] || "$here/../build.sh" aarch64 "$work/build"

# Factory: a TPM with Tarwin's two NV indices, slot A active.
rm -rf "$work/tpm" && mkdir -p "$work/tpm"
swtpm socket --tpm2 --tpmstate dir="$work/tpm" --server type=unixio,path="$work/tpm.data" \
  --flags not-need-init --daemon --pid file="$work/tpm.pid"
while [ ! -S "$work/tpm.data" ]; do sleep 0.1; done
$chain provision "$work/tpm.data" a
kill "$(cat "$work/tpm.pid")" 2>/dev/null || true
while kill -0 "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done
# swtpm serves one QEMU process and exits with it.
serve_tpm() {
  rm -f "$work/tpm.ctrl"
  swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.ctrl" \
    --daemon --pid file="$work/tpm.pid"
  while [ ! -S "$work/tpm.ctrl" ]; do sleep 0.1; done
}
trap 'kill "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null || true' EXIT

# Chain: boot set A, its signature, the enrolled release root and the
# revocation list in memory, all described in /chosen.
$chain root "$signature" "$work/root.der"
$chain revocations 26 11 1 "$work/revocations"
size() { wc -c < "$1" | tr -d ' '; }
set_base=0x60000000 signature_base=0x62000000 root_base=0x62100000 revocations_base=0x62101000
machine="-machine virt,virtualization=on,gic-version=3,iommu=smmuv3 -cpu max -smp 2 -m 8G -display none
  -chardev socket,id=tpm,path=$work/tpm.ctrl -tpmdev emulator,id=tpm0,chardev=tpm
  -device tpm-tis-device,tpmdev=tpm0"
serve_tpm
# shellcheck disable=SC2086
"$qemu" $machine -machine dumpdtb="$work/virt.dtb" >/dev/null 2>&1
$chain tree "$work/virt.dtb" "$work/soc.dtb" \
  tarwin,verified-boot=flag tarwin,iommu-covers-all=flag \
  tarwin,devicetree-specification=cells:0,4 \
  tarwin,boot-storage=cells:1,1,4,64,0 \
  tarwin,utc=u64:"$utc" \
  tarwin,release-root=u64:$root_base,"$(size "$work/root.der")" \
  tarwin,revocations=u64:$revocations_base,"$(size "$work/revocations")" \
  tarwin,boot-set-a=u64:$set_base,"$(size "$archive")",$signature_base,"$(size "$signature")"
serve_tpm
rm -f "$work/console"
# shellcheck disable=SC2086
timeout "$seconds" "$qemu" $machine -serial file:"$work/console" \
  -kernel "$work/build/tarboot.img" -dtb "$work/soc.dtb" \
  -device loader,file="$archive",addr=$set_base,force-raw=on \
  -device loader,file="$signature",addr=$signature_base,force-raw=on \
  -device loader,file="$work/root.der",addr=$root_base,force-raw=on \
  -device loader,file="$work/revocations",addr=$revocations_base,force-raw=on \
  >"$work/qemu.log" 2>&1 || true
cat "$work/console"
