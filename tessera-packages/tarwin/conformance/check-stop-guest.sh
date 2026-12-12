#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with the
# on-target `trace.stop-all` case (§28.5) and attach LLDB to the debug
# image's debugger stub over a serial line: a PCI 16550 port whose far end is
# a socket LLDB connects to. The stub stops every processor for as long as
# LLDB is connected. LLDB lists the processors as threads, reads each one's
# program counter and the image's memory and writes memory. It then sets a
# breakpoint in the loop the processors count in and continues: a processor
# stops the machine there. It steps that processor by one instruction,
# continues to the breakpoint again, deletes it, continues and interrupts
# the running machine. Last it writes one processor's register and detaches.
#
# The serial captures are scored as every guest plan is (guest/run-plan.sh):
# the guest itself observes that no processor ran while LLDB was connected
# while LLDB held it stopped, that a step ran one instruction of one
# processor, and that all of them ran again afterwards. Then the host holds
# what LLDB printed to the guest's capture (tarwin-trace/debug-image
# `GuestStopEvidence`).
#
# TARWIN_LLDB names the debugger; otherwise it is the one beside the Swift
# compiler on PATH.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
archs=${TARWIN_GUEST_ARCHS:-aarch64 x64 rv64}
lldb=${TARWIN_LLDB:-}
if [ -z "$lldb" ]; then
    # The toolchain says where it is installed; a launcher on PATH may not
    # be the debugger itself.
    resources=$(swiftc -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')
    lldb="$resources/../../bin/lldb"
    [ -x "$lldb" ] || lldb=$(command -v lldb) || {
        echo "stop guest: no lldb beside swiftc or on PATH" >&2; exit 2; }
fi
# The symbol lister beside the debugger, or the one on PATH.
nm=$(dirname -- "$lldb")/llvm-nm
[ -x "$nm" ] || nm=$(command -v llvm-nm) || nm=$(command -v nm) || {
    echo "stop guest: no llvm-nm or nm to find the image's symbols" >&2; exit 2; }
smp=${TARWIN_QEMU_SMP:-4}

work=$(mktemp -d)
plans=
trap 'for plan in $plans; do kill "$plan" 2> /dev/null || true; done; rm -rf "$work"' EXIT HUP INT TERM
printf '%s\n' "$archs" > "$work/archs.txt"
for arch in $archs; do
    case $arch in
        aarch64) step=x2 ;;
        x64) step=rdx ;;
        rv64) step=a2 ;;
        *) echo "stop guest: unknown architecture $arch" >&2; exit 2 ;;
    esac
    socket="$work/$arch.sock"
    # What LLDB writes into the image's memory: eight bytes nobody chose.
    written=0x$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
    printf '%s\n' "$written" > "$work/$arch.written.txt"
    TARWIN_GUEST_ARCHS=$arch TARWIN_GUEST_KEEP="$work" \
    TARWIN_QEMU_HARDWARE="-chardev socket,id=debugger,path=$socket,server=on,wait=off \
-device pci-serial,chardev=debugger" \
        nice -n 10 sh "$here/guest/run-plan.sh" "stop guest" trace.stop-all &
    plan=$!
    plans="$plans $plan"
    # The machine exists once QEMU has made the socket; the image is kept
    # just before.
    while [ ! -S "$socket" ]; do
        kill -0 "$plan" 2> /dev/null || { wait "$plan" || true
            echo "stop guest: the $arch machine never started" >&2; exit 1; }
        sleep 1
    done
    site=0x$(tarwin_conformance_compile "$nm" "$work/check.$arch.elf" |
        sed -n 's/^0*\([0-9a-fA-F]*\) . guest_debug_spin_site$/\1/p')
    [ "$site" != 0x ] || {
        echo "stop guest: the $arch image has no guest_debug_spin_site" >&2; exit 1; }
    {
        echo "settings set plugin.process.gdb-remote.packet-timeout 300"
        echo "target create $work/check.$arch.elf"
        echo "process connect unix-connect://$socket"
        # The image runs where it was linked.
        echo "target modules load --file check.$arch.elf --slide 0"
        echo "thread list"
        thread=1
        while [ "$thread" -le "$smp" ]; do
            echo "thread select $thread"
            echo "register read pc"
            thread=$((thread + 1))
        done
        echo "memory read -s 8 -f x -c 1 '&guest_debug_cell'"
        echo "memory write -s 8 '&guest_debug_cell' $written"
        echo "memory read -s 8 -f x -c 1 '&guest_debug_cell'"
        # The log is cut at these marks (GuestStopEvidence).
        echo "script print('mark breakpoint')"
        echo "breakpoint set -a $site"
        echo "process continue"
        echo "register read pc"
        echo "script print('mark step')"
        echo "thread step-inst"
        echo "register read pc"
        echo "script print('mark again')"
        echo "process continue"
        echo "register read pc"
        echo "script print('mark interrupt')"
        echo "breakpoint delete -f"
        # The machine runs with no breakpoint: only the interrupt stops it.
        echo "script import threading; threading.Timer(3, lambda process=lldb.debugger.GetSelectedTarget().GetProcess(): process.SendAsyncInterrupt()).start()"
        echo "process continue"
        echo "script print('stopped' if lldb.debugger.GetSelectedTarget().GetProcess().GetState() == lldb.eStateStopped else 'running')"
        echo "script print('mark register')"
        echo "thread select 2"
        echo "register write $step 0"
        echo "register read $step"
        echo "process detach"
    } > "$work/$arch.lldb"
    nice -n 10 timeout "${TARWIN_LLDB_TIMEOUT_SECONDS:-600}" "$lldb" --batch --no-lldbinit \
        --source "$work/$arch.lldb" < /dev/null > "$work/$arch.lldb.log" 2>&1 || {
        echo "stop guest: LLDB did not finish its session with the $arch machine" >&2
        tail -n 40 "$work/$arch.lldb.log" >&2 || true
        exit 1
    }
    wait "$plan" || {
        echo "stop guest: LLDB's session with the $arch machine:" >&2
        cat "$work/$arch.lldb.log" >&2 || true
        exit 1
    }
    if [ -n "${TARWIN_STOP_KEEP:-}" ]; then
        mkdir -p "$TARWIN_STOP_KEEP"
        cp "$work/$arch.lldb.log" "$work/$arch.serial.log" "$TARWIN_STOP_KEEP/"
    fi
done

(
    export TARWIN_STOP_EVIDENCE="$work"
    tarwin_conformance_compile swift test \
        --package-path "$here/../tarwin-trace/debug-image" -j 2 \
        --filter guestProcessorsStoppedForLldbAreTheOnesLldbSaw
)
echo "stop guest: LLDB saw every processor stopped where the guest stopped it"
