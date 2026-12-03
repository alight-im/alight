# tarwin-panic

Kernel panics, watchdogs and recovery: Tarwin.md §30. The package depends
only on `kcore` and compiles in the kernel's no-allocation Embedded Swift
profile (`check-embedded.sh`). Choices the spec leaves open are in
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
| Recovery (§30.3) | `Recovery.swift` | Repair, reinstall, erase after credential confirmation and diagnostics export, for a kernel booted from the recovery boot set |

## Boundaries

The kernel composition supplies `PanicPlatform` (interrupt masking, stop
interrupts, the §28.4 record writer, reset), `WatchdogRegisterIO` (mapped
register access) and the heartbeats: the scheduler calls
`LockupDetector.noteScheduled`, the timer interrupt `timerInterrupt`.

## On a running machine

`tests/LivePanicProbe/run.sh` boots this package, `kcore` and the section
28.4 record writer of `tarwin-trace` as Embedded Swift on QEMU's four-CPU
`sbsa-ref` machine (GICv3, generic timer, Arm generic watchdog), with the
section 30.2 intervals and the train's watchdog policy, across four boots:

1. 60 s of scheduling: the watchdog is serviced and nothing fires. Then one
   CPU stops taking interrupts; its neighbour's timer interrupt finds the
   hard lockup at 20 s and panics. The others stop on an interrupt, the
   stalled CPU only on the pseudo-NMI. The record is written and the
   machine is reset.
2. The record is validated in the RAM that survived the reset: the cause,
   how each CPU was stopped, its registers and its backtrace. It is
   collected. Then one CPU stops scheduling but takes interrupts: its own
   timer interrupt finds the soft lockup at 10 s.
3. That record is checked. Then every CPU stops with interrupts masked, and
   the watchdog resets the machine.
4. No record exists, and the reset came one timeout after the last service.

It needs `qemu-system-aarch64`, `clang` and `ld.lld` on `PATH`, and takes
about a second after the build: the machine's clock is driven by its
instruction counter.

## Not established here

The probe is aarch64 on an emulator. In it each CPU's loop stands in for
the scheduler, the log tail is only the encoded cause and there is no trace
tail. Nothing has run on physical hardware; the x64 and RISC-V watchdog
drivers, the mirror of the record to firmware storage, the kernel dump,
critical-service supervision and recovery have run only on the host
against models. The probe does not check the generic watchdog's
previous-boot indication (PN-027).

## Tests

`swift test --filter TarwinPanicTests` (or one suite, for example
`--filter HardwareWatchdogTests`) on the host;
`tests/LivePanicProbe/run.sh` on the emulated machine.
