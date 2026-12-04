#!/bin/sh
# Boot a recovery boot set (Tarwin §6.5 rule 4) whose kernel is the recovery
# program, through `tarboot`, and drive it with `tarwin-recover` over the
# machine's serial port (decision PN-059).
#
# The kernel image is linked, signed and packed into `BOOT-RECOVERY` with
# `tarboot`'s own tools and a disposable identity, beside a slot A set of
# `tarboot`'s test kernel. The machine is QEMU's `virt` for aarch64 or rv64
# with a TPM, entered as `tarboot`'s SoC harness enters it: `tarboot` at EL2
# (aarch64) or in HS-mode after the machine's SBI firmware (rv64), the
# sets, the enrolled root and the revocation list in memory, the chain's
# statements in the device tree. With the chain stating the recovery key
# held, `tarboot` verifies the recovery set, measures it and enters its
# kernel under section 6.6 with slot 2 in the boot information. Before
# that, the same kernel image is booted as slot A's kernel and must serve
# nobody.
#
# The device's parts (two slot images, one damaged, and a device block) are
# loaded into RAM the device tree reserves. Asked over the serial line:
# status, the diagnostics, a repair that needs a train it is not given, the
# restore from the train, an erase with the wrong credential and with the
# right one, the reinstall of both slots, and a restart. What the device did
# is read out of the machine's memory through QEMU's monitor and checked on
# the host; nothing is judged by what the tool prints.
#
#   run.sh [aarch64|rv64]
#
# Needs qemu-system-aarch64 8.2 or later, or qemu-system-riscv64 10.1 or
# later with SBI firmware that grants supervisor mode landing pads and shadow
# stacks, without which `tarboot` refuses the machine (QEMU names another
# binary, TARBOOT_SBI another firmware image than the emulator's own;
# TARBOOT_INTEGRITY=in-force has the chain enter `tarboot`, and `tarboot` the
# kernel, with landing pads enforced in supervisor mode), an
# OpenSSL that signs ML-DSA-65 (OPENSSL names another binary), swtpm and
# python3 on PATH, and the Embedded Swift toolchain. RECOVERY_SET_WORK names
# a directory to build in and keep; RECOVERY_PROBE_SCRATCH the host tools'
# build directory.
set -eu

mine=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$mine/.." && pwd)
arch=${1:-aarch64}
case $arch in
  aarch64) qemu_binary=${QEMU:-qemu-system-aarch64} ram=0x40000000
    board="-machine virt,virtualization=on,gic-version=3,iommu=smmuv3 -cpu max" ;;
  rv64) qemu_binary=${QEMU:-qemu-system-riscv64} ram=0x80000000
    board="-machine virt,aia=aplic-imsic,iommu-sys=on -cpu max,svadu=off,svade=on
      ${TARBOOT_SBI:+-bios $TARBOOT_SBI}" ;;
  *) echo "usage: run.sh [aarch64|rv64]" >&2; exit 2 ;;
esac

kept=${RECOVERY_SET_WORK:-}
work=${kept:-$(mktemp -d)}
qemu=
cleanup() {
  [ -z "$qemu" ] || kill "$qemu" 2>/dev/null || true
  kill "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null || true
  rm -rf "$work/identity"
  [ -n "$kept" ] || rm -rf "$work"
}
trap cleanup EXIT HUP INT TERM

# The host tools.
scratch=${RECOVERY_PROBE_SCRATCH:+--scratch-path $RECOVERY_PROBE_SCRATCH}
mkdir -p "$work"
# shellcheck disable=SC2086
nice -n 10 swift build -j 2 --package-path "$package" $scratch --product tarwin-recover \
  >"$work/host-build.log" 2>&1 &&
  nice -n 10 swift build -j 2 --package-path "$package" $scratch \
    --product tarwin-recovery-bench >>"$work/host-build.log" 2>&1 ||
  { cat "$work/host-build.log" >&2; exit 1; }
# shellcheck disable=SC2086
bin=$(swift build --package-path "$package" $scratch --show-bin-path)

# `tarboot`'s tools, payload and the images of a set: its harness, sourced.
# Its scripts start each other by path, so they have to be executable in
# this checkout.
here=$(CDPATH= cd -- "$package/../../tarboot/soc/qemu" && pwd)
chmod +x "$here"/*.sh "$here/../build.sh"
TARBOOT_ARCH=$arch
export TARBOOT_ARCH
. "$here/common.sh"
prepare >"$work/tarboot-build.log" 2>&1 || { cat "$work/tarboot-build.log" >&2; exit 1; }
trap cleanup EXIT HUP INT TERM
. "$here/tpm.sh"

# The recovery kernel, as a signed kernel image, and the two sets.
mkdir -p "$work/kernel"
sh "$mine/build.sh" "$arch" "$work/kernel"
image kernel "$work/kernel/recovery-kernel.pie" "$set/recovery-kernel"
pack_set BOOT A 1
pack_set BOOT-RECOVERY recovery 1 "$set/recovery-kernel"
pack_set AS-SLOT-A A 1 "$set/recovery-kernel"

# The device's parts, 1 GiB into RAM, away from everything the harness and
# QEMU load low in it.
dir=$work/device
rm -rf "$dir" && mkdir -p "$dir/exported"
parts=$((ram + 0x40000000))
"$bin/tarwin-recovery-bench" probe-media "$dir" "$(printf '%x' $parts)"
. "$dir/layout"
reserved=$(printf '%x,%x' $((parts + 0x08000000)) 0x18100000)

# Factory and chain, as tarboot/soc/qemu/run.sh sets them up.
chain="python3 $here/soc_chain.py"
serve_tpm() {
  rm -f "$work/tpm.ctrl"
  swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.ctrl" \
    --daemon --pid file="$work/tpm.pid"
  while [ ! -S "$work/tpm.ctrl" ]; do sleep 0.1; done
}
size() { wc -c < "$1" | tr -d ' '; }
at() { printf '0x%x' $((ram + $1)); }
root_base=$(at 0x22100000) revocations_base=$(at 0x22101000)
place() { # property, archive, signature, archive address, signature address
  sets="$sets tarwin,$1=u64:$4,$(size "$2"),$5,$(size "$3")"
  loads="$loads -device loader,file=$2,addr=$4,force-raw=on
    -device loader,file=$3,addr=$5,force-raw=on"
}
show() { cat "$work/console" "$work/qemu.log" >&2 2>/dev/null || true; }

# Start the machine with a newly made TPM (slot A active) and wait until
# `tarboot` has entered a kernel. Its serial port is a socket
# `tarwin-recover` connects to and a log of everything written to it; its
# monitor reads a pipe.
boot() { # slot A's set, the chain's statement about the recovery key or nothing
  rm -rf "$work/tpm" && mkdir -p "$work/tpm"
  tpm_offline "$work" provision a
  $chain root "$set/$1.SIG" "$work/root.der"
  $chain revocations 26 11 1 "$work/revocations"
  sets= loads=
  place boot-set-a "$set/$1.TIR" "$set/$1.SIG" "$(at 0x20000000)" "$(at 0x22000000)"
  place boot-set-recovery "$set/BOOT-RECOVERY.TIR" "$set/BOOT-RECOVERY.SIG" \
    "$(at 0x28000000)" "$(at 0x2a000000)"
  machine="$board -smp 2 -m 8G -display none -no-reboot
    -chardev socket,id=tpm,path=$work/tpm.ctrl -tpmdev emulator,id=tpm0,chardev=tpm
    -device tpm-tis-device,tpmdev=tpm0"
  serve_tpm
  # shellcheck disable=SC2086
  "$qemu_binary" $machine -machine dumpdtb="$work/virt.dtb" >/dev/null 2>&1
  # shellcheck disable=SC2086
  $chain tree "$work/virt.dtb" "$work/chain.dtb" "$arch" \
    tarwin,verified-boot=flag tarwin,iommu-covers-all=flag ${2:-} \
    tarwin,devicetree-specification=cells:0,4 \
    tarwin,boot-storage=cells:1,1,4,64,0 \
    tarwin,utc=u64:"$(date +%s)" \
    tarwin,release-root=u64:$root_base,"$(size "$work/root.der")" \
    tarwin,revocations=u64:$revocations_base,"$(size "$work/revocations")" \
    $sets
  python3 "$mine/reserve.py" "$work/chain.dtb" "$work/soc.dtb" "$reserved"
  serve_tpm
  # What firmware enters: `tarboot`, or the stage of `tarboot`'s harness that
  # has firmware switch landing pads and shadow stacks on for supervisor mode
  # and then enters `tarboot`.
  entered="-kernel $work/build/tarboot.img"
  case ${TARBOOT_INTEGRITY:-} in
    '') ;;
    in-force)
      [ "$arch" = rv64 ] || { echo "run.sh: TARBOOT_INTEGRITY is for rv64" >&2; exit 2; }
      tarboot_base=$(at 0x1000000)
      clang -target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax \
        -DTARBOOT_BASE="$tarboot_base" -c "$here/integrity-stage.S" -o "$work/integrity-stage.o"
      ld.lld --image-base 0 -Ttext 0 --oformat binary -o "$work/integrity-stage.img" \
        "$work/integrity-stage.o"
      entered="-kernel $work/integrity-stage.img
        -device loader,file=$work/build/tarboot.img,addr=$tarboot_base,force-raw=on" ;;
    *) echo "run.sh: TARBOOT_INTEGRITY takes in-force" >&2; exit 2 ;;
  esac
  rm -f "$work/monitor" "$work/line" "$work/console"
  mkfifo "$work/monitor"
  # shellcheck disable=SC2086
  timeout 3600s "$qemu_binary" $machine \
    -chardev socket,id=line,path="$work/line",server=on,wait=off,logfile="$work/console" \
    -serial chardev:line -monitor stdio \
    $entered -dtb "$work/soc.dtb" $loads \
    -device loader,file="$work/root.der",addr=$root_base,force-raw=on \
    -device loader,file="$work/revocations",addr=$revocations_base,force-raw=on \
    -device loader,file="$dir/slot-a.img",addr="$slot_a",force-raw=on \
    -device loader,file="$dir/slot-b.img",addr="$slot_b",force-raw=on \
    -device loader,file="$dir/device.img",addr="$device",force-raw=on \
    <"$work/monitor" >"$work/qemu.log" 2>&1 &
  qemu=$!
  exec 3>"$work/monitor"
  tries=0
  until grep -q '^tarboot: kernel measured and installed' "$work/console" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -ge 1200 ] || ! kill -0 "$qemu" 2>/dev/null ||
      grep -q '^tarboot: stopped' "$work/console" 2>/dev/null; then
      show; echo "$arch: tarboot did not enter the kernel of $1" >&2; exit 1
    fi
    sleep 0.1
  done
}

# The recovery program erases and reinstalls: booted as slot A's kernel,
# with no recovery decision made, the same image must serve nobody. The
# line stays silent after `tarboot`'s last word and no request is answered.
boot AS-SLOT-A
if "$bin/tarwin-recover" "unix:$work/line" --wait 20 status >"$work/status" 2>&1; then
  cat "$work/status" >&2
  echo "$arch: the recovery kernel served a host when booted as slot A" >&2
  exit 1
fi
if sed '1,/^tarboot: kernel measured and installed/d' "$work/console" | grep -q .; then
  show; echo "$arch: the recovery kernel spoke when booted as slot A" >&2; exit 1
fi
kill "$qemu" 2>/dev/null || true
wait "$qemu" 2>/dev/null || true
qemu=
exec 3>&-
while kill -0 "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done
echo "$arch: booted as slot A, the recovery kernel serves nobody"

# The chain states the recovery key held: `tarboot` boots the recovery set.
boot BOOT tarwin,recovery-key=flag

saved() { # file, bytes
  tries=0
  while [ ! -f "$1" ] || [ "$(wc -c <"$1")" -ne "$2" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 600 ] || { echo "the machine's memory was not saved: $1" >&2; exit 1; }
    sleep 0.1
  done
}
ask() { # expected exit status, tarwin-recover's command...
  expected=$1
  shift
  set +e
  "$bin/tarwin-recover" "unix:$work/line" --wait 600 "$@" >>"$work/host.log" 2>&1
  status=$?
  set -e
  if [ "$status" -ne "$expected" ]; then
    cat "$work/host.log" >&2; show
    echo "$arch: tarwin-recover $1 exited with $status, not $expected" >&2
    exit 1
  fi
}
save() { # what the device block must show
  rm -f "$dir/saved-slot-a.img" "$dir/saved-slot-b.img" "$dir/saved-device.img"
  {
    echo "pmemsave $slot_a $slot_bytes \"$dir/saved-slot-a.img\""
    echo "pmemsave $slot_b $slot_bytes \"$dir/saved-slot-b.img\""
    echo "pmemsave $device $device_bytes \"$dir/saved-device.img\""
  } >&3
  saved "$dir/saved-slot-a.img" "$slot_bytes"
  saved "$dir/saved-slot-b.img" "$slot_bytes"
  saved "$dir/saved-device.img" "$device_bytes"
  "$bin/tarwin-recovery-bench" probe-check "$dir" "$1"
}

tries=0
until "$bin/tarwin-recover" "unix:$work/line" --wait 20 status >"$work/status" 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -lt 30 ] || { cat "$work/status" >&2; show; echo "$arch: the recovery kernel never answered" >&2; exit 1; }
done
ask 0 status
echo "$arch: tarboot verified the recovery set and its kernel answers over the serial line"

# The diagnostics: the recovery kernel's own log and the measurement log
# `tarboot` wrote. `tarboot` states no
# panic record of a previous kernel, so the kernel exports none.
ask 0 export "$dir/exported"
[ -s "$dir/exported/recovery-log" ]
[ -s "$dir/exported/measurement-log" ]
[ ! -e "$dir/exported/panic-record" ]
echo "$arch: the recovery log and tarboot's measurement log were exported; the boot loader states no panic record"

# Slot B has a damaged file: without its train it cannot be recovered.
ask 1 recover
started=$(date +%s)
ask 0 recover --train-b "$dir/train-b"
took=$(($(date +%s) - started))
save kept
echo "$arch: slot B restored from its train over the serial line in ${took} s"

# An erase needs the user's credential.
ask 1 erase <"$dir/credential.wrong"
save kept
ask 0 erase <"$dir/credential"
ask 0 recover --train-a "$dir/train-a" --train-b "$dir/train-b"
save erased
echo "$arch: erased after the credential was confirmed, both slots reinstalled"

# The restart resets the machine through firmware, which ends the emulator.
ask 0 restart
set +e
wait "$qemu"
status=$?
set -e
qemu=
exec 3>&-
if [ "$status" -ne 0 ]; then
  show
  echo "$arch: the machine ended with status $status instead of resetting" >&2
  exit 1
fi
echo "$arch recovery boot set: verified and entered by tarboot; status, export, repair, restore, erase, reinstall and restart over the serial line passed"
