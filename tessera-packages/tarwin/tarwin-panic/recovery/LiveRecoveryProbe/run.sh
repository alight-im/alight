#!/bin/sh
# Run the recovery program on an emulated machine and drive it with
# `tarwin-recover` over the machine's serial port (see Probe.swift): QEMU's
# `virt` for aarch64 (a PL011) and for rv64 (a 16550A), and QEMU's q35
# for x64 (a 16550A, with the probe as the machine's firmware). The harness loads two
# slot images, one damaged, a device block and a panic record into the
# machine's RAM, then asks for everything section 30.3 names: status, the
# diagnostics, a repair that needs a train it is not given, the restore from
# the train, an erase with the wrong credential and with the right one, the
# reinstall of both slots after it, and a restart. What the device did is
# read out of the machine's memory through QEMU's monitor and checked on the
# host; nothing is judged by what the tool prints.
#
#   run.sh [aarch64|x64|rv64]...  (all three when none is named)
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
qemu=
cleanup() {
  [ -z "$qemu" ] || kill "$qemu" 2>/dev/null || true
  rm -rf "$out"
}
trap cleanup EXIT HUP INT TERM

# The host tools build into the package's own build directory, or into
# RECOVERY_PROBE_SCRATCH when the caller names another.
scratch=${RECOVERY_PROBE_SCRATCH:+--scratch-path $RECOVERY_PROBE_SCRATCH}
# shellcheck disable=SC2086
nice -n 10 swift build -j 2 --package-path "$package" $scratch --product tarwin-recover \
  >"$out/build.log" 2>&1 &&
  nice -n 10 swift build -j 2 --package-path "$package" $scratch \
    --product tarwin-recovery-bench >>"$out/build.log" 2>&1 ||
  { cat "$out/build.log" >&2; exit 1; }
# shellcheck disable=SC2086
bin=$(swift build --package-path "$package" $scratch --show-bin-path)

# Wait until QEMU has written all of a memory range it was asked to save.
saved() { # file, bytes
  tries=0
  while [ ! -f "$1" ] || [ "$(wc -c <"$1")" -ne "$2" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 600 ] || { echo "the machine's memory was not saved: $1" >&2; exit 1; }
    sleep 0.1
  done
}

[ $# -gt 0 ] || set -- aarch64 x64 rv64
for arch in "$@"; do
  dir=$out/$arch
  mkdir "$dir" "$dir/exported"
  sh "$here/build.sh" "$arch" "$dir"
  case $arch in
    aarch64) ram=40000000 ;;
    x64) ram=1000000 ;;
    rv64) ram=80000000 ;;
    *) echo "usage: run.sh [aarch64|x64|rv64]..." >&2; exit 2 ;;
  esac
  "$bin/tarwin-recovery-bench" probe-media "$dir" "$ram"
  . "$dir/layout"

  # The machine: its serial port is a socket `tarwin-recover` connects to,
  # its monitor reads the commands written to a pipe.
  mkfifo "$dir/monitor"
  load="-device loader,file=$dir/slot-a.img,addr=$slot_a,force-raw=on
    -device loader,file=$dir/slot-b.img,addr=$slot_b,force-raw=on
    -device loader,file=$dir/device.img,addr=$device,force-raw=on
    -device loader,file=$dir/panic.img,addr=$panic,force-raw=on"
  common="-accel tcg -smp 1 -m 1G -nodefaults -display none -no-reboot
    -chardev socket,id=line,path=$dir/line,server=on,wait=off -serial chardev:line
    -monitor stdio"
  case $arch in
    aarch64)
      # shellcheck disable=SC2086
      timeout 3600s qemu-system-aarch64 -machine virt -cpu cortex-a57 $common $load \
        -kernel "$dir/live-recovery-probe.elf" -semihosting-config enable=on,target=native \
        <"$dir/monitor" >"$dir/qemu.log" 2>&1 &
      ;;
    x64)
      # The probe is the machine's firmware, a ROM. The serial port is an
      # explicit ISA one (nodefaults makes none): the 16550 at 0x3f8. The
      # chipset is strapped to let its reset control reset the machine,
      # which QEMU's is not by default, and the debug exit device is how a
      # failing probe ends the emulator with a status.
      # shellcheck disable=SC2086
      timeout 3600s qemu-system-x86_64 -machine q35 -cpu max $common $load \
        -bios "$dir/live-recovery-probe.rom" -global ICH9-LPC.noreboot=false \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
        <"$dir/monitor" >"$dir/qemu.log" 2>&1 &
      ;;
    rv64)
      # shellcheck disable=SC2086
      timeout 3600s qemu-system-riscv64 -machine virt -cpu rv64 $common $load \
        -bios "$dir/live-recovery-probe.elf" \
        <"$dir/monitor" >"$dir/qemu.log" 2>&1 &
      ;;
  esac
  qemu=$!
  exec 3>"$dir/monitor"
  tries=0
  while [ ! -S "$dir/line" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 100 ] || { cat "$dir/qemu.log" >&2; echo "the machine did not start" >&2; exit 1; }
    sleep 0.1
  done

  ask() { # expected exit status, tarwin-recover's command...
    expected=$1
    shift
    set +e
    "$bin/tarwin-recover" "unix:$dir/line" --wait 600 "$@" >>"$dir/host.log" 2>&1
    status=$?
    set -e
    if [ "$status" -ne "$expected" ]; then
      cat "$dir/host.log" "$dir/qemu.log" >&2
      echo "$arch: tarwin-recover $1 exited with $status, not $expected" >&2
      exit 1
    fi
  }
  save() { # what the device block must show
    rm -f "$dir/saved-slot-a.img" "$dir/saved-slot-b.img" "$dir/saved-device.img"
    {
      # The file's name is quoted: the monitor would read its first `/` as
      # a division of the size before it.
      echo "pmemsave $slot_a $slot_bytes \"$dir/saved-slot-a.img\""
      echo "pmemsave $slot_b $slot_bytes \"$dir/saved-slot-b.img\""
      echo "pmemsave $device $device_bytes \"$dir/saved-device.img\""
    } >&3
    saved "$dir/saved-slot-a.img" "$slot_bytes"
    saved "$dir/saved-slot-b.img" "$slot_bytes"
    saved "$dir/saved-device.img" "$device_bytes"
    "$bin/tarwin-recovery-bench" probe-check "$dir" "$1"
  }

  # A request sent before the device has set its port up is lost with the
  # receiver's FIFO, as on a cable plugged in before the device is ready:
  # ask until the device answers.
  tries=0
  until "$bin/tarwin-recover" "unix:$dir/line" --wait 20 status >/dev/null 2>&1; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || { cat "$dir/qemu.log" >&2; echo "$arch: the device never answered" >&2; exit 1; }
  done
  ask 0 status
  # The diagnostics: the panic record the device exports is the one the
  # stopped kernel committed, byte for byte, and the recovery kernel's own
  # log comes with it.
  ask 0 export "$dir/exported"
  cmp "$dir/exported/panic-record" "$dir/panic-record.expected"
  [ -s "$dir/exported/recovery-log" ]
  # The seeded boot evidence reached the exported slot state as a
  # revision-2 artifact with a positive watchdog-reset indication.
  [ "$(od -An -tu1 -j4 -N1 "$dir/exported/slot-state" | tr -d " ")" = 2 ]
  flags=$(od -An -tu1 -j5 -N1 "$dir/exported/slot-state" | tr -d " ")
  [ $((flags & 8)) -eq 8 ]
  [ "$(od -An -tu1 -j48 -N1 "$dir/exported/slot-state" | tr -d " ")" = 1 ]
  echo "$arch: the panic record and the recovery log were exported over the serial line"

  # Slot B has a damaged file: without its train it cannot be recovered.
  ask 1 recover
  # With it, the slot is restored; the train crosses the serial line.
  started=$(date +%s)
  ask 0 recover --train-b "$dir/train-b"
  took=$(($(date +%s) - started))
  save kept
  echo "$arch: slot B restored from its train over the serial line in ${took} s"

  # An erase needs the user's credential.
  ask 1 erase <"$dir/credential.wrong"
  save kept
  ask 0 erase <"$dir/credential"
  # An erased device has no slot to boot until both are reinstalled.
  ask 0 recover --train-a "$dir/train-a" --train-b "$dir/train-b"
  save erased
  echo "$arch: erased after the credential was confirmed, both slots reinstalled"

  # The restart resets the machine, which ends the emulator.
  ask 0 restart
  set +e
  wait "$qemu"
  status=$?
  set -e
  qemu=
  exec 3>&-
  if [ "$status" -ne 0 ]; then
    cat "$dir/qemu.log" >&2
    echo "$arch: the machine ended with status $status instead of resetting" >&2
    exit 1
  fi
  echo "$arch live recovery: status, export, repair, restore, erase, reinstall and restart over the serial line passed"
done
