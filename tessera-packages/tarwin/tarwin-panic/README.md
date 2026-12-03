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

## Not established here

Tests run on the host against models of the hardware. No booted kernel
calls these paths yet, and no physical watchdog, NMI or warm reset has been
exercised.

## Tests

`swift test --filter TarwinPanicTests` (or one suite, for example
`--filter HardwareWatchdogTests`).
