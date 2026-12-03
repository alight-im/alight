# tarwin-panic

Kernel panics, watchdogs and recovery: Tarwin.md §30. The package depends
only on `kcore`, compiles in the kernel's no-allocation Embedded Swift
profile (`check-embedded.sh`) and is held to the §8.1 kernel profile
(`tests/check-kernel-profile.sh`): every function is callable in any
context and every `unsafe` states its invariant. Choices the spec leaves open are in
[decisions.md](decisions.md).

| Part | Source | What it does |
| --- | --- | --- |
| Panic cause (§30.1) | `PanicCause.swift` | Every invariant violation of §30.1 as a cause with its §35 code, and its checksummed encoding |
| Capture (§28.4) | `CaptureArea.swift`, `Backtrace.swift` | Per-CPU register and backtrace slots, published once and sealed; a stack walker that never leaves the stacks it is given |
| Panic sequence (§30.1) | `PanicCoordinator.swift` | One owner; stop the other CPUs (interrupt, then NMI), write the record through `PanicPlatform`, dump on debug images, reset through firmware |
| Lockups (§30.2 item 2) | `Lockup.swift` | Soft (10 s without scheduling) and hard (20 s without interrupts) detectors; `timerInterrupt` is the timer path's one call, `checkHard` the NMI path's |
| Watchdog servicing (§30.2 item 1) | `Watchdog.swift` | Services a `PlatformWatchdog` only while the scheduler makes decisions |
| Watchdog drivers (§30.2 item 1) | `GenericWatchdog.swift`, `ChipsetWatchdog.swift`, `SoCWatchdog.swift` | The Arm generic watchdog, the chipset watchdog (ACPI WDAT) and the SoC's (DesignWare APB), all over `WatchdogRegisterIO` |
| Critical services (§30.2 item 3) | `CriticalServices.swift` | The table `tessera.init` registers; a service that is not restarted in time panics |
| Panic entries (§30.1, §25.2) | `Sources/TarwinPanicEntry/PanicEntry.swift` | The linked kernel's entries: `tarwinPanic(_:context:)`, `tarwin_stack_check_failed` (what the stack protector's `__stack_chk_fail` calls), `tarwin_panic_stop` for the stop interrupt and NMI, `tarwin_panic_in_progress`, and the capture entries, over one installation built in boot-provided memory |
| Panic record (§28.4, §30.1) | `record/Sources/TarwinPanicRecord/PanicRecord.swift` (package `record/`) | Joins the capture area to `tarwin-trace`'s record writer, kernel log and trace rings: `reportPanicCause` is a composition's `publish`, `writePanicRecord` its `writeRecord` |
| Kernel faults (§18.3, §30.1) | `faults/Sources/TarwinPanicFaults/` (package `faults/`) | A kernel fault as each architecture port's trap frame holds it: `cause` is the panic's cause (unexpected fault, tag-check corruption, trap site), `captureKernelFault` the faulting CPU's registers and backtrace |
| Recovery (§30.3) | `Recovery.swift` | Repair, reinstall, erase after credential confirmation and diagnostics export, for a kernel booted from the recovery boot set |

## Boundaries

The kernel composition supplies `PanicPlatform` (interrupt masking, stop
interrupts, the §28.4 record writer, reset), `WatchdogRegisterIO` (mapped
register access) and the heartbeats: the scheduler calls
`LockupDetector.noteScheduled`, the timer interrupt `timerInterrupt`.

The linked kernel uses the `TarwinPanicEntry` module instead of composing
`PanicPlatform` itself. Boot calls `installPanicEntry` once with pinned
memory (`panicEntryBytesRequired` says how much); from then on any kernel
code panics with `tarwinPanic`, and the stop interrupt and NMI handlers
call `tarwin_panic_stop`. The module reaches the machine through fourteen
link-time symbols, `tarwin_panic_platform_*`, listed with their contracts
at the top of `PanicEntry.swift`; each must be callable with interrupts
masked and must not block or allocate. A panic before the installation
(PN-033) publishes its cause, resets and halts. `check-embedded.sh` links
the entries the way the kernel links and fails if anything but those
symbols, the freestanding memory routines and the stack protector's own
symbols is left undefined, then links tarwin-security's stack-protector
runtime and checks its call to `tarwin_stack_check_failed` resolves.

A kernel fault the architecture port classifies as a panic
(`armExceptionDisposition`, `x64ExceptionDisposition`,
`rvExceptionDisposition` returning `kernelPanic`) reaches `tarwinPanic`
through the `TarwinPanicFaults` module (package `faults/`), which reads the
port's trap frame by its published offsets. `MachineKernelFaultFrame.cause`
gives the cause: the faulting program counter, the syndrome (ESR on
aarch64, vector and error code on x64, scause on rv64), the fault address
when the fault has one, `TARWIN-P0003` for a synchronous tag-check fault,
and the trap site's code when the fault is a trap
instruction at a program counter the image's trap-site table knows.
`captureKernelFault`, called from `tarwin_panic_platform_capture` on the
faulting CPU, writes the interrupted registers and the backtrace from the
interrupted frame, so the record shows the fault and not the trap handler.
The composition keeps what the frame does not hold: which frame the CPU is
panicking on, its stack bounds, the trap-site table, and machine checks
(the ports report those apart from `kernelPanic`; their cause is
`PanicCause.uncorrectableMemoryError` built from the error record).

## On a running machine

`tests/LivePanicProbe/run.sh` boots this package, `kcore`, the kernel
log, per-CPU trace rings and section 28.4 record writer of `tarwin-trace`
and the stack protector's runtime of `tarwin-security` as Embedded Swift on
three four-CPU machines, with the section 30.2 intervals and the train's
watchdog policy:

- aarch64, QEMU's `sbsa-ref`: GICv3, whose priorities give the pseudo-NMI,
  the generic timer and the Arm generic watchdog (`GenericWatchdog`).
- x64, QEMU's `q35`: local APICs, whose NMI delivery is the forced stop, the
  time stamp counter and the chipset's TCO watchdog, driven by
  `ChipsetWatchdog` from a Watchdog Action Table. The probe is that
  machine's firmware (decision PN-040): it starts at the reset vector,
  starts the other CPUs and writes the table.
- rv64, QEMU's `virt`: the probe runs in supervisor mode over a machine-mode
  firmware shim that is part of its image (decision PN-041). The shim owns
  the timer and the inter-hart interrupt, and forces a stop into a hart
  whatever the supervisor has masked, which is the pseudo-NMI. The watchdog
  is a 6300ESB on the PCI bus, driven by `ChipsetWatchdog` from a Watchdog
  Action Table the probe writes.

The run is `Probe.swift`, the same on all three; a machine is the `Machine.swift`
and `Boot.S` of its directory. Every panic goes through the
`TarwinPanicEntry` entries, with the probe defining the
`tarwin_panic_platform_*` symbols. Each CPU's scheduling passes and timer
interrupts are trace events on its ring, CPU 0's loop is the service that
drains the log and the rings, and a panic's record takes its log and trace
tails from them (decision PN-038). Five boots:

1. 60 s of scheduling: the watchdog is serviced and nothing fires. Then one
   CPU stops taking interrupts; its neighbour's timer interrupt finds the
   hard lockup at 20 s and panics. The others stop on an interrupt, the
   stalled CPU only on the NMI or pseudo-NMI. The record is written and the
   machine is reset.
2. The record is validated in the RAM that survived the reset: the cause,
   how each CPU was stopped, its registers and its backtrace; the log tail
   (the boot's entry, the panic's diagnostic report, then the cause); and
   the trace tail, in which every CPU's events run backwards in time from
   the panic and the stalled CPU's end a hard-lockup interval before the
   others'. It is collected. Then one CPU stops scheduling but takes interrupts: its own
   timer interrupt finds the soft lockup at 10 s.
3. That record is checked; in its trace tail the CPU that stopped
   scheduling shows interrupts alone. Then one CPU writes eight bytes past a buffer
   in a frame compiled with the stack protector: `__stack_chk_fail` calls
   `tarwin_stack_check_failed`, which panics with `TARWIN-P0003` from
   running code rather than from an interrupt.
4. That record is checked: the cause, the panicking CPU's own registers and
   backtrace, the others stopped by interrupt. Then every CPU stops with
   interrupts masked, and the watchdog resets the machine.
5. No record exists, and the reset came one timeout after the last service.

`run.sh` takes the machines to run (`aarch64`, `x64`, `rv64`; all three when
none is named). It needs the machine's `qemu-system-aarch64`,
`qemu-system-x86_64` or `qemu-system-riscv64`, `clang`,
`ld.lld` and `llvm-objcopy` on `PATH`. Each machine's clock is driven by
its instruction counter, so the intervals are the machine's own time and do
not depend on the host's load.

## On the hosted machine

`tests/HostedPanic` is a package of its own that joins this one to the
hosted architecture port (`tarwin-arch-hosted`), the record writer
(`tarwin-trace`) and the slot selector (`tarwin-boot`). It boots a small
kernel on a hosted machine: one loop per CPU standing in for the scheduler,
a timer interrupt per CPU driving `LockupDetector`, the watchdog serviced
from CPU 0's loop through `WatchdogServicer`, and a `PanicPlatform` made of
the machine's panic hardware, a capture of each CPU's state and host return
addresses, and `capturePanic` writing into the reset domain's reserved
region. The machine's counter is moved by the test, so the intervals are
the specified ones. Across resets of one reset domain it shows:

- a scheduling kernel servicing the watchdog and never being reset; then a
  CPU that masks interrupts found by another CPU's timer once the hard
  interval has passed, stopped by NMI, and recorded; the next boot finds a
  warm software reset, a valid record naming the cause, every CPU's stop
  status, registers and backtrace, collects it and finds the region clear;
- a CPU that takes interrupts but stops scheduling found by its own timer
  after the soft interval and not before;
- a kernel whose CPUs all stop with interrupts masked reset by the
  watchdog one timeout after its last service, leaving no record and a
  watchdog reset indication;
- two CPUs failing at once leaving one owner and one record;
- a kernel that panics on every boot of an unconfirmed slot using up the
  slot's tries through `chooseSlot`, after which the other slot boots and
  runs, each boot collecting the record the one before left;
- on a machine with a firmware error store (`tarwin-trace`'s `ErstStore`
  over a modelled ERST), a panic's record collected from the store after
  the reserved RAM is lost, byte for byte the record that was in RAM, with
  records other software left in the store untouched; a later panic
  replacing an uncollected one; and a store that never answers, is full or
  has an unusable table costing the panic a bounded wait and leaving the
  RAM record and the reset as they were.

## Not established here

The probe runs on emulators only. On x64 and rv64 the Watchdog Action Table
is the probe's own, written as a firmware for the device would, not one a
firmware shipped. On rv64 the forced stop is the probe's own firmware shim,
not an SBI implementation's or the resumable-NMI extension, and the
watchdog is a PCI device rather than a RISC-V SoC's (`SoCWatchdog` runs on
no machine here). In it each CPU's loop stands in for
the scheduler and the stack guard is drawn from the counter because the
machine has no entropy source. The record module's functions declare no
context and are not run through the kernel-profile checker, because the
trace package's functions they call declare none (PN-039). Nothing has run on physical hardware; the SoC watchdog
driver, the mirror of the record to firmware storage, the kernel dump,
critical-service supervision and recovery have run only on the host
against models; the firmware error store in the hosted runs is a model of
ERST, not a firmware's. On the hosted machine the kernel is the test's own
composition, not the hosted kernel image, and the slot state is held by the
test rather than by firmware storage. The panic entries have run on the host and in the probe;
the linked kernel (`tessera/build/tarwin-kernel`) does not define
`tarwin_panic_platform_*` yet, and a panic before the installation has run
only on the host. `TarwinPanicFaults` has run on the host against frames
the tests lay out and read back through the ports' own frame views; no
port's trap entry has filled a frame for it, since the linked kernel halts
on a kernel fault instead of calling it. None of the three ports has a
reset through firmware for `tarwin_panic_platform_reset` to call. The probe does not check either watchdog's
previous-boot indication (PN-027).

## Tests

`swift test --filter TarwinPanicTests` (or one suite, for example
`--filter HardwareWatchdogTests`) and
`swift test --filter TarwinPanicEntryTests` on the host;
`check-embedded.sh` and `tests/check-kernel-profile.sh` for the three
kernel targets; `tests/LivePanicProbe/run.sh` on the emulated machines;
`swift test --filter HostedPanicTests` in `tests/HostedPanic` on the
hosted machine.
`swift test --filter TarwinPanicRecordTests` and `check-embedded.sh` in
`record/` for the record module.
`swift test --filter TarwinPanicFaultsTests`, `check-embedded.sh` and
`check-kernel-profile.sh` in `faults/` for the kernel-fault module.
