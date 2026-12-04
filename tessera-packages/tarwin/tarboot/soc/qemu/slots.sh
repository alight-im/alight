#!/bin/sh
# Section 6.5 on a machine: tarboot's raw payload (TARBOOT_ARCH) on QEMU `virt`
# choosing between slot A, slot B and the recovery set as boot sets are
# refused, across the restarts it asks for.
#
#   slots.sh <work directory> [<seconds per scenario>]
#
# Every scenario runs the machine until the test kernel powers it off or
# tarboot stops, then checks the console (which set the kernel was entered
# from, which section 35 codes tarboot printed and how often) and the TPM
# (the protected slot variable and the anti-rollback counter). Between runs
# the harness changes the slot variable the way the running system would
# (confirming a boot, arming an update, requesting recovery).
#
# Exit status 0 only when every scenario holds. Needs what boot.sh needs.
set -eu
work=${1:?usage: slots.sh <work directory> [<seconds per scenario>]}
seconds=${2:-900}
here=$(cd "$(dirname "$0")" && pwd)
. "$here/common.sh"
. "$here/tpm.sh"
prepare
pack_set A A 1
pack_set A-newer A 3
pack_set B B 1
pack_set recovery recovery 3
# Slot A's set with one byte changed after signing.
python3 - "$set/A.TIR" "$set/A-damaged.TIR" <<'DAMAGE'
import sys
archive = bytearray(open(sys.argv[1], "rb").read())
archive[len(archive) // 2] ^= 1
open(sys.argv[2], "wb").write(archive)
DAMAGE
cp "$set/A.SIG" "$set/A-damaged.SIG"

utc=$(date +%s)
failures=0
scenario=
boot() { # scenario name, slot A's set, [B's set], [recovery set]; TARBOOT_TPM passes through
  scenario=$1
  echo "== $scenario"
  TARBOOT_PREBUILT=1 \
    TARBOOT_SET_B=${3:+$set/$3.TIR} TARBOOT_SIG_B=${3:+$set/$3.SIG} \
    TARBOOT_SET_RECOVERY=${4:+$set/$4.TIR} TARBOOT_SIG_RECOVERY=${4:+$set/$4.SIG} \
    sh "$here/run.sh" "$set/$2.TIR" "$set/$2.SIG" "$utc" "$work" "$seconds" > "$work/console.slots"
  grep -E '^(tarboot|TARWIN|BOOT-TEST|  slot=)' "$work/console.slots" || true
  tpm_offline "$work" state | tee "$work/state.slots"
}
fail() {
  echo "slots.sh: $scenario: $1" >&2
  failures=$((failures + 1))
}
entered() { # the set the kernel was entered from: A, B or R
  grep -q '^BOOT-TEST PASS' "$work/console.slots" || { fail "the kernel did not pass"; return; }
  grep -q "^  slot=$1" "$work/console.slots" || fail "the kernel was not entered from $1"
}
stopped() {
  grep -q '^tarboot: stopped' "$work/console.slots" || fail "tarboot did not stop"
  ! grep -q '^BOOT-TEST' "$work/console.slots" || fail "a kernel was entered"
}
code() { # section 35 code, times printed
  [ "$(grep -c "TARWIN-$1" "$work/console.slots")" = "$2" ] || fail "$1 was not printed $2 times"
}
state() { # the text `soc_chain.py state` prints
  [ "$(cat "$work/state.slots")" = "$1" ] || fail "protected state is not: $1"
}

# A new slot whose set fails its signature gets its three tries, then the
# other slot boots; nothing restores the tries it spent.
boot "damaged A, good B" A-damaged B
code B0001 3; code B0003 1; entered B
state "active=B a=0- b=2- recovery=0 floor=1"

# Once the system confirms it, a slot boots without spending tries.
tpm_offline "$work" update b=3+
TARBOOT_TPM=keep boot "confirmed B" A-damaged B
code B0001 0; entered B
state "active=B a=0- b=3+ recovery=0 floor=1"

# A confirmed boot raises the anti-rollback counter to its set's version.
boot "new A at version 3" A-newer B
entered A
state "active=A a=2- b=3- recovery=0 floor=1"
tpm_offline "$work" update a=3+
TARBOOT_TPM=keep boot "confirmed A at version 3" A-newer B
entered A
state "active=A a=3+ b=3- recovery=0 floor=3"

# An update to an older set is refused below the counter and falls back.
tpm_offline "$work" update active=b
TARBOOT_TPM=keep boot "B below the counter" A-newer B
code B0002 3; code B0003 1; entered A
state "active=A a=3+ b=0- recovery=0 floor=3"

# A confirmed slot whose set no longer verifies is not retried forever: it
# loses its confirmation, runs out of tries, and recovery boots.
TARBOOT_TPM=keep boot "confirmed A damaged, B spent" A-damaged B recovery
code B0001 3; entered R
state "active=A a=0- b=0- recovery=0 floor=3"

# A recovery request boots the recovery set once and leaves both slots alone.
boot "first boot" A B recovery
entered A
tpm_offline "$work" update recovery=1
TARBOOT_TPM=keep boot "recovery requested" A B recovery
entered R
state "active=A a=2- b=3- recovery=0 floor=1"
TARBOOT_TPM=keep boot "after recovery" A B recovery
entered A

# The recovery key combination boots the recovery set for as long as it is
# held and never touches the slots (section 6.2 rule 3, decision BO-078).
boot "before the key" A B recovery
entered A
state "active=A a=2- b=3- recovery=0 floor=1"
TARBOOT_RECOVERY_KEY=1 TARBOOT_TPM=keep boot "recovery key held" A B recovery
code B0003 0; entered R
state "active=A a=2- b=3- recovery=0 floor=1"
TARBOOT_TPM=keep boot "key released" A B recovery
entered A
state "active=A a=1- b=3- recovery=0 floor=1"

# With every set refused or absent tarboot stops; it does not restart forever.
boot "nothing bootable" A-damaged
code B0001 3; stopped
state "active=B a=0- b=0- recovery=0 floor=1"

[ $failures = 0 ] || { echo "slots.sh: $failures checks failed" >&2; exit 1; }
echo "slots.sh: every slot scenario held"
