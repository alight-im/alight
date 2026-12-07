import DocKit

/// Package-owned operator, validation and architecture contract for kernel panics, watchdogs and recovery.
///
/// Converted from `tessera-packages/tarwin/tarwin-panic/README.md`. The conversion preserves the source prose, tables, links
/// and command blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-panic", path: "tarwin/panic/operator-contract")
enum PanicRecoveryOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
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
        | Watchdog drivers (§30.2 item 1) | `GenericWatchdog.swift`, `ChipsetWatchdog.swift`, `SoCWatchdog.swift` | The Arm generic watchdog (with stopped-state and offset readback proofs), the chipset watchdog (exact ACPI WDAT validation, including countdown-bit coverage and running-state service proof where offered) and the SoC's (DesignWare APB, including reset-count truncation, exact custom-table evidence, dual-timeout initial-period and readback proofs), all over `WatchdogRegisterIO` |
        | Critical services (§30.2 item 3) | `CriticalServices.swift` | The table `tessera.init` registers; a service that is not restarted in time panics |
        | Critical-service entries (§30.2 item 3, §25.2) | `Sources/TarwinCriticalEntry/CriticalEntry.swift` | The linked kernel's fixed symbols for supervisor/service registration, band-filtered process loss, pre-jetsam protection, restart-failure reports and deadline polling, over one serialized table built in boot-provided memory |
        | Panic entries (§30.1, §25.2) | `Sources/TarwinPanicEntry/PanicEntry.swift` | The linked kernel's entries: `tarwinPanic(_:context:)`, the fixed invariant entries for failed assertions, allocator corruption and lock-order cycles, `tarwin_stack_check_failed` (what the stack protector's `__stack_chk_fail` calls), `tarwin_panic_stop` for the stop interrupt and NMI, `tarwin_panic_in_progress`, and the capture entries, over one installation built in boot-provided memory |
        | Watchdog entries (§30.2, §25.2) | `Sources/TarwinWatchdogEntry/WatchdogEntry.swift` | The linked kernel's fixed symbols for CPU online/offline, idle transitions, scheduler heartbeats, timer and hard-interrupt lockup checks, hardware watchdog service, suspend/resume and the panic path's last service, over one installation built in boot-provided memory |
        | Panic record (§28.4, §30.1) | `record/Sources/TarwinPanicRecord/` (package `record/`) | Joins the capture area to `tarwin-trace`'s record writer, kernel log and trace rings: `reportPanicCause` is a composition's `publish`, `writePanicRecord` its `writeRecord`, and `readPanicEvidence` the validated streaming reader for archived boot-failure evidence; `tarwin-panic-inspect` the host renderer that turns exact exported records into a canonical human-readable diagnosis; `KernelDumpMemoryInventory` the allocation-free boot memory-map inventory that feeds `writePanicKernelMemoryDump` and `tarwin-debug-image`'s commit-last full-memory dump writer |
        | Kernel faults and fatal machine checks (§18.3, §18.5, §30.1) | `faults/Sources/TarwinPanicFaults/` (package `faults/`) | A kernel fault as each architecture port's trap frame holds it: `cause` is the panic's cause (unexpected fault, tag-check corruption, trap site), `captureKernelFault` the faulting CPU's registers and backtrace; the architecture-specific machine-check conversion preserves fatal memory-error evidence as `TARWIN-P0007` |
        | Recovery rules (§30.3) | `Recovery.swift` | What a kernel booted from the recovery boot set may do and in what order: repair, reinstall, erase after credential confirmation, diagnostics export |
        | Recovery operations (§30.3) | `recovery/Sources/TarwinPanicRecovery/` (package `recovery/`) | Those rules joined to what they govern: `repairSlot` verifies a slot's boot set and reads its whole system image before making it bootable, `reinstallSlot` runs `tarwin-update`'s reinstallation under the session, `restoreSlot` fetches a slot's train and writes back what the slot has lost, `recoverSlots` recovers both slots in one operation (repair in place, restore from the slot's train when repair refuses), `eraseDevice` performs the erase, `exportDiagnostics` streams the permitted artifacts with panic records gated by `validatePanicRecordEvidence`, `MemoryRecoveryLog` is the bounded canonical recovery-operation audit exported as the recovery-log artifact, and `RecoveryProgram` performs each of these when a host asks over a `RecoveryLink` |
        | Recovery link over a serial port (§30.3) | `recovery/Sources/TarwinPanicRecovery/SerialLink.swift`, `recovery/LiveRecoveryProbe/` | `SerialRecoveryLink`, a polled `RecoveryLink` over a PL011 or a 16550 (PN-056), and the probe that runs `RecoveryProgram` over it on emulated aarch64, x64 and rv64 machines against `tarwin-recover` (PN-057, PN-066). |
        | Recovery link over USB CDC ACM (§30.3) | `recovery/Sources/TarwinPanicRecovery/UsbLink.swift` | `UsbCdcAcmFunction`, a polled USB device-side CDC ACM function over a composition's `UsbDeviceController` (descriptors, enumeration, ACM controls, endpoint halt as controller state, separately sized bulk and notification endpoints, newest-state `SERIAL_STATE` interrupt notification, full/high-speed bulk packets with exact-full-packet termination, and fail-closed stream loss across wire damage, reset, deconfiguration or reconfiguration), and `UsbCdcRecoveryLink` adapting its byte stream to the unchanged closed recovery protocol (PN-088, PN-090, PN-102); enumeration is exact about USB's default/addressed/configured states and retires partial endpoint state when configuration fails (PN-103); consumed receive-packet scratch is erased so no second credential copy survives the program's frame scrub (PN-089). |
        | Recovery boot set (§6.5 rule 4, §30.3) | `recovery/RecoveryBootSet/` | The recovery program as the kernel image of a signed recovery boot set: the §6.6 entries for aarch64, x64 and rv64, the boot information admitted through tarboot's canonical deep ownership validator and generated 52-train window, the recovery slot required, the runs that have `tarboot` verify the set and enter it on emulated aarch64 and rv64 machines (PN-059, PN-060, PN-091), the x64 kernel-image build and entry (PN-067) and the q35 UEFI recovery-chain harness (PN-076). |
        | Recovery host (§30.3) | `recovery/Sources/TarwinRecoveryHost/`, `recovery/Sources/tarwin-recover/` | The other end of the `RecoveryLink`, for the machine a device in recovery is cabled to: `RecoveryHost` makes each request and serves the device's train reads and artifact frames, `TrainDirectories` and `ExportDirectory` are trains and exports as files, `tarwin-recover` is the command-line tool; `TarwinRecoveryInspect` and `tarwin-recovery-inspect` validate and render exported recovery-log, slot-state and measurement-log evidence |
        """#)

        DocText("Boundaries").docHeading(1).tocID("boundaries")

        DocMarkdown(#"""
        The kernel composition supplies `PanicPlatform` (interrupt masking, stop
        interrupts, the §28.4 record writer, reset) and `WatchdogRegisterIO` (mapped
        register access) when composing the mechanisms directly; the linked kernel uses
        the fixed entry modules instead.

        The linked kernel uses the `TarwinPanicEntry` module instead of composing
        `PanicPlatform` itself. Boot calls `installPanicEntry` once with pinned
        memory (`panicEntryBytesRequired` says how much); from then on any kernel
        code panics with `tarwinPanic`, assertion, allocator and lock-order
        mechanisms report their §30.1 invariant failures through the fixed
        `tarwin_assertion_failed`, `tarwin_assert`, `tarwin_allocator_corruption`
        and `tarwin_lock_order_cycle` entries, and the stop interrupt and NMI handlers
        call `tarwin_panic_stop`. The module reaches the machine through fourteen
        link-time symbols, `tarwin_panic_platform_*`, listed with their contracts
        at the top of `PanicEntry.swift`; each must be callable with interrupts
        masked and must not block or allocate. A panic before the installation
        (PN-033) publishes its cause, resets and halts. `check-embedded.sh` links
        the entries the way the kernel links and fails if anything but those
        symbols, the freestanding memory routines and the stack protector's own
        symbols is left undefined, then links tarwin-security's stack-protector
        runtime and checks its call to `tarwin_stack_check_failed` resolves.

        `TarwinWatchdogEntry` likewise has one `installWatchdogEntry` in pinned boot
        memory (`watchdogEntryBytesRequired` says how much). The composition forwards
        its CPU hotplug, idle, scheduler, timer, hard-interrupt and clock-service call
        sites to the `tarwin_watchdog_*` symbols and supplies the machine through
        `tarwin_watchdog_platform_*`: maximum timeout (zero when the machine has no
        watchdog hardware), start, service, stop, the once-per-boot reset indication,
        the debug-image lockup report and the hard-lockup source's CPU-local arm,
        disarm and interrupt-attribution operations (PN-085).
        The timer and hard-interrupt entries take the
        interrupted frame and hand it untouched to the panic capture. A release-image
        lockup panic goes directly into `tarwinPanic`; `tarwin_watchdog_extend` gives
        the panic sequence one last hardware service only when the watchdog had been
        armed. A performance-counter or pseudo-NMI interrupt reaches
        `tarwin_watchdog_hard_interrupt` only after the architecture handler has
        excluded the panic stop cause; the entry itself then asks the platform whether
        the overflow is the watchdog's. An overflow belonging to a profiler or another
        owner runs no lockup check, while one the watchdog owns is checked even when
        the counter could not be restarted, so losing the next heartbeat cannot hide
        a CPU already stopped. CPU bring-up and teardown call
        `tarwin_watchdog_hard_source_arm` and `tarwin_watchdog_hard_source_disarm` on
        the CPU itself; a CPU whose source cannot arm keeps its neighbour's timer
        observation, never a false claim of NMI coverage. Lockup detection installs
        whether or not the machine has usable
        watchdog hardware — the two defences of §30.2 stand on their own — and
        `tarwin_watchdog_hardware_present` says whether a usable servicer exists
        (PN-065), while `tarwin_watchdog_take_reset_indication` takes the hardware's
        once-per-boot evidence that the previous boot ended in a watchdog reset, when
        it has a dependable indication (PN-079). `check-embedded.sh`
        keeps every one of those entries as a link root and fails if anything besides
        the watchdog and panic platform boundaries, the freestanding memory routines
        and the stack protector's symbols remains undefined.

        `TarwinCriticalEntry` gives §30.2 rule 3 the same linked-kernel surface
        (PN-078). Boot installs one `CriticalServiceTable` in pinned memory
        (`criticalEntryBytesRequired` says how much). `tessera.init` registration,
        service registration, process loss and restart-failure reports go through
        `tarwin_critical_register_supervisor`, `tarwin_critical_register`,
        `tarwin_critical_process_lost` and `tarwin_critical_restart_failed`; the
        timer owner reads `tarwin_critical_next_deadline` and calls
        `tarwin_critical_poll`. Process management can report every exit through
        `tarwin_critical_process_ended` with the band evidence it already owns:
        ordinary exits return without taking the supervision lock, while critical
        exits enter the serialized loss path. Before memory pressure terminates a
        selected victim, `tarwin_critical_process_would_jetsam` either lets a
        noncritical victim proceed or panics as §13.10 requires, preserving the
        victim and footprint evidence (PN-094). Service registration carries the
        registration's Monotonic time, so a replacement at or after its deadline is
        refused without clearing the outstanding panic timer (PN-093). The module
        itself serializes the table with a short spin lock after masking interrupts,
        publishes each restart through `tarwin_critical_platform_restart` while that
        serialization still holds, and raises unrecoverable losses through
        `tarwinPanic` only after the table is unlocked. The machine boundary is
        `tarwin_critical_platform_mask_interrupts`, `unmask_interrupts`, `relax`
        and `restart`; all are leaf operations in kernel context and must not
        allocate, sleep or re-enter the entries.

        A kernel fault the architecture port classifies as a panic
        (`armExceptionDisposition`, `x64ExceptionDisposition`,
        `rvExceptionDisposition` returning `kernelPanic`) reaches `tarwinPanic`
        through the `TarwinPanicFaults` module (package `faults/`), which reads the
        port's trap frame by its published offsets. `MachineKernelFaultFrame.cause`
        gives the cause: the faulting program counter, the syndrome (ESR on
        aarch64, vector and error code on x64, scause on rv64), the fault address
        when the fault has one, `TARWIN-P0003` for a synchronous tag-check fault,
        and the trap site's code when the fault is a trap
        instruction at a program counter the image's trap-site table knows. `KernelTrapTable`
        is that table reader: it validates the exact `.tirtrap` count, entries, ordering,
        padding and architecture trap-instruction encodings once at boot, then performs
        bounded binary lookup without allocation.
        `captureKernelFault`, called from `tarwin_panic_platform_capture` on the
        faulting CPU, writes the interrupted registers and the backtrace from the
        interrupted frame, so the record shows the fault and not the trap handler.
        The composition keeps what the frame does not hold: which frame the CPU is
        panicking on, its stack bounds and the trap-site table. Machine checks,
        SErrors and rv64 hardware-error actions are reported by the ports apart from
        `kernelPanic`; when their outcome is panic the module's
        `x64MachineCheckPanicCause`, `armMachineCheckPanicCause` or
        `rvMemoryErrorPanicCause` converts the fatal outcome into
        `PanicCause.uncorrectableMemoryError` (PN-084). That conversion preserves the
        architecture's primary error-status word in `subject`, its auxiliary syndrome
        in `detail` and a physical address only when the record proves one. Survivable,
        copy-fixup, user-termination, corrected and diagnostic outcomes produce no
        panic cause.
        """#)

        DocText("On a running machine").docHeading(1).tocID("on-a-running-machine")

        DocMarkdown(#"""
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
        `tarwin_panic_platform_*` symbols. Scheduling, timer interrupts, CPU
        hotplug and watchdog arming and servicing go through the `TarwinWatchdogEntry`
        entries, with the machine defining the `tarwin_watchdog_platform_*` symbols
        (decision PN-063). Each CPU's scheduling passes and timer interrupts are
        trace events on its ring, CPU 0's loop is the service that drains the log
        and the rings, and a panic's record takes its log and trace tails from them
        (decision PN-038). Five boots:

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
        """#)

        DocText("On the hosted machine").docHeading(1).tocID("on-the-hosted-machine")

        DocMarkdown(#"""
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
          watchdog one timeout after its last service, leaving no record; the
          watchdog driver then reports that reset once where the hardware keeps
          its indication across it (the chipset's on q35, the 6300ESB on `virt`)
          and reports none on sbsa-ref, whose reset clears the generic watchdog's
          frame, and reports none on any boot that followed something else
          (PN-051);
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
        """#)

        DocText("Recovery").docHeading(1).tocID("recovery")

        DocMarkdown(#"""
        The recovery boot set's kernel holds one `RecoverySession` and performs
        §30.3's four operations through the `TarwinPanicRecovery` module (package
        `recovery/`), which depends on `tarwin-update`, `tarwin-boot` and `trfs`
        (PN-044).

        **Repair** (`repairSlot`) rewrites nothing in the slot. It reads the slot's
        boot set back and has the device's own verifier (`TrainAuthority`, the one
        `tarwin-update` installs with) authenticate it, holds its security version
        to the anti-rollback floor, requires it to name this slot, and then reads
        the whole system image under the root the boot set signs
        (`scrubSystemSnapshot`): every directory, every page of every file, every
        link target. TRFS authenticates each sector against that root, so a slot
        passes only when every reachable sector is the release's; a measured mount
        alone reads the root and would pass an image with a damaged file. Only then
        is protected slot state written: the slot active, unconfirmed, with a full
        set of tries. Slot state that cannot be read or is malformed is written
        anew with the other slot out of the boot order (PN-045, PN-046). A scrub
        enumerates each directory once and reads each page once, in memory the
        caller gives (two words for each entry listed and not yet read).

        **Reinstall** (`reinstallSlot`) is `TarwinUpdate.reinstallSlot` (its UP-032)
        under the session: refused in the middle of an erase, preceded by a rebuild
        of unreadable slot state, and reported to the session, which is what makes
        an erased device repairable again.

        **Restore** (`restoreSlot`) is `TarwinUpdate.restoreSlot` (its UP-036) under
        the session, for a slot repair refuses: the slot's train is fetched through
        a `TrainTransport` into staging memory, authenticated there, and only a
        whole train for this slot reaches the device. With `repair` set, a boot set
        or system volume the slot still holds intact is left as it is and only the
        slot state is armed; without it everything is written. A source that stops
        leaves the device untouched and the same call continues the fetch; a train
        for the other slot is refused before anything is read or written. Like a
        reinstallation it is refused in the middle of an erase, rebuilds unreadable
        slot state first and is reported to the session (PN-049).

        **Both slots** (`recoverSlots`) is the recovery of the device. The slot
        protected slot state names active is recovered last, so it ends as the slot
        to boot and the other as its fallback; slot A is when that state cannot be
        read. Each slot is repaired in place when it holds what its boot set signs,
        and otherwise restored from the train a `SlotTrainSource` has for it,
        through one staging memory used for one train at a time. A slot that cannot
        be recovered (no train, a train that is refused) is left as it was and does
        not cost the other its recovery: the result names each slot's outcome and
        the slot that boots next, or none when the device still boots recovery. A
        source that stops returns the slot, artifact and offset; the same call with
        the same `DeviceRecovery` continues the fetch and does not scrub or write a
        slot that already has its outcome. After an erase the first slot is
        restored and the second, if intact, repaired (PN-050).

        **Erase** (`eraseDevice`, `continueErase`) asks the secure element for its
        verdict on the credential, then destroys the keys, removes the enrollment
        and discards the user data, in that order, through `EraseDevice`. A step
        that fails stops the erase where it is; `continueErase` resumes it (PN-047).

        **Export** (`exportDiagnostics`) streams each artifact the session permits
        from a `DiagnosticSource` to a `DiagnosticSink` with its SHA-256, and
        writes the slot-state artifact itself (layout at `writeSlotStateArtifact`),
        including the preserved watchdog-reset indication as explicit tri-state
        evidence rather than a false negative (PN-079).
        Artifacts are independent; nothing on the device changes (PN-048).
        `BootDiagnosticSource` is the source on a device `tarboot` started: the
        previous kernel's panic record at the boot information block's address,
        only when that address is inside the memory map's panic-record extent and
        `validatePanicRecordEvidence` validates the committed record, every CPU
        section and every complete log and trace tail record there, as exactly that
        record's bytes; the TCG event log the block names; the recovery log as the program-written bounded audit (`MemoryRecoveryLog`, PN-080) and the dump as
        byte ranges the composition holds (PN-052, PN-069).

        **The program** (`RecoveryProgram`, PN-053) is what the recovery boot set's
        kernel runs. It holds the one `RecoverySession`, the device's parts (a
        `RecoveryMachine`: key chain, driver inventory, slot volumes, boot-set
        store, protected slot state, secure element, diagnostic source, bounded recovery audit, the trains
        the device carries) and a `RecoveryLink`, an ordered byte stream to a host.
        `serve()` takes one frame from the host and performs it: `status`,
        `recover` (`recoverSlots`), `erase` with the credential the user entered,
        `continueErase`, `export` and `restart`. There is no other request: no
        shell, nothing that reads or writes memory or storage by address. A slot
        whose train the device does not carry is fetched from the host a frame at a
        time, and authenticated by `restoreSlot` exactly as a carried one; an
        export is streamed to the host through `exportDiagnostics`, and an artifact
        counts as exported only when the host says it kept it. A host that stops
        serving a train is told the slot, artifact and offset reached, and the next
        `recover` continues from there. A frame is a 16-byte header ("TRCV", kind,
        revision, payload length, CRC-32C) and a payload; `Link.swift` and
        `Program.swift` give the layout of every frame and answer. A frame that is
        damaged, too long, of an unknown kind or out of place is answered
        `rejected` and changes nothing; bytes that are not a frame are passed over
        until one begins. The credential's bytes are zeroed in the frame memory
        before the answer is sent, also when the frame carrying them is refused. Every
        accepted request and its outcome, refusal and restart decision is one fixed-width
        entry in the audit; credential bytes and user data are never event fields
        (PN-080).
        The program allocates nothing: it works in the frame and staging memory it
        is given.

        **The host's end** (`TarwinRecoveryHost`, PN-054) is a library and the tool
        `tarwin-recover` built on it. `RecoveryHost` speaks the program's frames
        over any byte stream: `readStatus`, `recover` (serving each train read the
        device makes from a `HostTrainSource`), `erase` with a credential,
        `continueErase`, `export` into a `HostArtifactStore`, and `restart`. It
        keeps an exported artifact only when every byte arrived and their SHA-256
        is the one the device sent, and tells the device so; anything else is
        discarded and the device does not count it as exported. A request that
        failed (the cable dropped a frame, a frame arrived damaged) leaves the host
        unsettled: before the next request it asks `status` again and moves the
        device out of whatever request it was still inside, so a second run of the
        same command continues. The credential is zeroed in the host's buffers when
        the request returns. `FileDescriptorStream` carries the frames over a file
        descriptor and is also a `RecoveryLink`, so the same type is either end of
        a serial line or a socket. It puts the descriptor in non-blocking mode:
        a full cable write waits only the stream's configured deadline, as a silent
        read does. When a serial terminal is opened with a rate, the rate is first
        translated into the host platform's termios representation — numeric on
        Darwin, encoded `B…` constants on Linux and musl, including those systems'
        extended rates through 4 Mbit/s where they exist — and an unrepresentable
        rate is refused before terminal settings are changed. The terminal is opened
        non-blocking, so an absent physical line cannot leave the tool inside `open`
        before the cable's bounded read/write behavior starts.

        `tarwin-recover <device> <command>` takes a serial device path or
        `unix:<socket>`: `status`, `recover [--train-a <dir>] [--train-b <dir>]`,
        `erase` (the credential is read from standard input without echo),
        `continue-erase`, `export <dir>` and `restart`. A train directory holds the
        files `manifest`, `manifest.signature`, `boot-set`, `boot-set.signature` and
        `system.delta`; an export directory receives `panic-record`, `kernel-dump`,
        `measurement-log`, `slot-state` and `recovery-log`, each written under a
        temporary name, readable by its owner only, and renamed once it is whole.
        It exits 0 when the device did everything asked, 1 when it did not, 2 when
        the command line is wrong or the device cannot be reached.

        `tarwin-recovery-inspect <artifact> <file>` (PN-081) is the exact-evidence
        renderer for the recovery export's small canonical artifacts. `recovery-log`
        validates the bounded operation audit and renders every retained event in
        sequence order with its raw fields plus decoded operation meaning;
        `slot-state` renders both revision-1 and revision-2 slot evidence without
        ever turning an unknown watchdog indication into false; `measurement-log`
        walks the TCG crypto-agile log exactly to its end and renders each event's
        PCR, type, SHA-256 and payload bytes, adding printable ASCII only beside the
        unchanged hexadecimal evidence. Damaged or trailing bytes produce no partial
        report. Panic records and kernel dumps remain the work of
        `tarwin-panic-inspect` and `tarwin-dump-inspect`, beside their format owners.

        `swift run -c release tarwin-recovery-bench` in `recovery/` scrubs images of
        growing size on media that counts its reads. On 2026-12-03: 512 file pages
        (136 entries) took 2,853 sector reads, 4,096 pages (1,088 entries) 32,140
        and 16,384 pages (4,352 entries) 128,542: 5.6, 7.8 and 7.8 reads per page.
        It fails if the cost per page of the largest image exceeds three times the
        smallest's. It then restores a slot from its train, once holding the train
        already and once with a damaged file, at two image sizes, counting the
        slot's sector reads and writes. On 2026-12-03, for images of 3,164 and
        28,947 sectors: a kept slot took 3,167 and 28,950 reads and no writes
        (1.0 read per sector), a damaged one 1,593 and 14,484 reads and 3,167 and
        28,950 writes (0.5 reads and 1.0 write per sector). It fails if either cost
        per sector grows by more than half from the smaller image to the larger. Last it
        recovers both slots of a device (`recoverSlots`), once with both intact and
        once with a damaged file in slot B. On 2026-12-03, for devices of 6,328 and
        57,894 sectors: two intact slots took 5,706 and 64,280 reads, no write and
        no byte of a train (0.9 and 1.1 reads per sector); with slot B damaged,
        7,879 and 65,716 reads and 3,167 and 28,950 writes, all to slot B, and that
        slot's train alone. It fails if an intact slot is written to, if an intact
        device's trains are read, or if either cost per sector grows by more than
        half. Then it finds, validates and reads out a committed panic record
        through `BootDiagnosticSource`, behind memory maps of 64 and 4,096 entries.
        On 2026-12-04: a record of 24,759 bytes cost 103,991 bytes of memory read in
        674 reads, one of 929,975 bytes 3,150,135 in 20,645: 4.12 and 3.25 bytes
        read per record byte (fixed-format and exact tail validation, then export),
        the map read once. It fails if the map is read more than once or the cost
        per record byte grows by more than half. It then renders recovery logs and
        measurement logs of 4,096 and 65,536 entries through `TarwinRecoveryInspect`,
        printing artifact size, report size and time per artifact byte; it fails if
        that time grows by more than 2.5 times over the sixteen-fold evidence-size
        step, the shape quadratic validation or per-entry history scans would take.
        Last it runs the program against a host that counts the bytes on the link,
        with payloads of 64 KiB. On 2026-12-03: restoring slot B of devices of 6,328 and
        57,894 sectors moved 12,964,553 and 118,571,721 train bytes for 12,974,349
        and 118,658,893 bytes on the link (1.001 link bytes per train byte); a
        `status` request cost 88 link bytes and no read of either slot's volume on
        both; exporting records of 1, 16 and 128 MiB cost 1.0005, 1.0003 and 1.0002
        link bytes per record byte, each record byte read from the device once, at
        about 140 MiB/s. It fails if the link's cost per byte moved grows with the
        device or the export, if `status` costs more on the larger device or reads
        a slot's volume, or if a record byte is read twice.
        The same runs then go through `RecoveryHost` and `FileDescriptorStream`,
        the program on its own thread at the other end of a socket pair. On
        2026-12-03: restoring slot B of the same two devices, the host read 12,964,553
        and 118,571,721 train bytes, each once, for 12,974,437 and 118,658,981
        bytes on the cable (1.001 per train byte); the revision-1 `status` answer
        then cost 88 bytes while the current watchdog-evidence answer costs 96 by
        construction, and the round trip cost 52 to 67 microseconds on both;
        exports of 1, 16 and 128 MiB cost
        1.0006, 1.0003 and 1.0002 cable bytes per byte stored, at about 100 MiB/s
        with both ends hashing. It fails on the same conditions, and if the host
        reads more of a train than the train holds.
        Last it moves bytes through `SerialRecoveryLink` (PN-056) over both ports,
        against registers that always have the next byte and always have room. On
        2026-12-03: 1 and 16 MiB each way cost 2.0 register accesses per byte
        received on both ports and 2.0 (PL011) and 1.06 (16550, which fills its
        FIFO on one status read) per byte sent, at 120 to 190 MiB/s on the host;
        the wire, not the link, bounds a real line. It fails if the accesses per
        byte grow with the transfer.

        `recovery/LiveRecoveryProbe` (PN-057) runs the program where it is meant to
        run: `build.sh` compiles `RecoveryProgram` over the probe's machine as
        no-allocation Embedded Swift and links it for QEMU's `virt` machine
        (aarch64 over a PL011, rv64 over a 16550) and as the firmware of QEMU's
        q35 machine (x64 over a 16550, PN-066); `run.sh` loads two slots (B
        with a damaged file), a device block and a preserved panic record into the
        machine's RAM, and drives the program with `tarwin-recover` through the
        machine's serial port: `status`; `export`, whose panic record must equal
        the one loaded and whose revision-2 slot-state artifact must carry the
        harness-seeded positive watchdog-reset indication exactly; `recover` with
        no train, which repairs A and must leave B
        refused; `recover --train-b`, which restores B; `erase` with a wrong
        credential and then the right one; `recover` with both trains, which
        reinstalls the erased device; `restart`, after which the machine must
        reset. After the restore, the refused erase and the reinstall it saves the
        machine's memory through the emulator's monitor, and
        `tarwin-recovery-bench probe-check` scrubs each saved slot against its
        train's root and checks that the keys, credential and user data are kept
        or gone. On 2026-12-03 both runs passed, the restore of slot B (12.4 MiB
        of train) taking 268 s on aarch64 and 630 s on rv64 on a loaded host: the
        emulated processor is busy throughout and the host tool waits on it, so the
        time is the emulator's and says nothing of a device's line.

        `recovery/RecoveryBootSet` (PN-059) is that program as the kernel of a
        recovery boot set (§6.5 rule 4), started the way a device starts it.
        `build.sh` links it as a kernel image; `run.sh` has `tarboot`'s tools sign
        it, pack it as the kernel of `BOOT-RECOVERY` and sign the set, then starts
        `tarboot`'s SoC payload on QEMU's `virt` (aarch64 or rv64) with a TPM and
        the chain stating the recovery key held. `tarboot` verifies and measures the
        set and enters the kernel under §6.6: `aarch64/Entry.S` and `rv64/Entry.S`
        (PN-060: HS-mode, Sv48, landing pads where a chain enforces them, reset
        through SBI) map the image at the
        virtual base `tarboot` drew before any compiled code runs, and `Kernel.swift`
        admits the boot information block and memory map through tarboot's canonical
        deep ownership validator, with the producer held to the build's generated
        52-train compatibility window (PN-091), then serves only when the admitted
        block says the recovery slot was booted. From there the run is the probe's (status,
        export, repair, restore, erase, reinstall, restart, each change checked
        from saved memory), with two differences that come from the boot loader:
        the measurement log exported is the TCG event log `tarboot` wrote, and no
        panic record is exported, because `tarboot` states none in the block.
        Before that boot the run packs the same kernel image as slot A's kernel and
        boots it with no recovery decision: it must answer no request and write
        nothing to the line. On 2026-12-03 the run passed on aarch64, the restore of
        slot B taking 208 s on a loaded host; on 2026-12-04 it passed on rv64 (QEMU
        10.1 with OpenSBI 1.7; the emulator's own OpenSBI 1.5.1 is firmware `tarboot`
        refuses), the restore taking 528 s, and with
        `TARBOOT_INTEGRITY=in-force`, where firmware has landing pads enforced in
        supervisor mode before `tarboot` and the kernel run, taking 723 s.
        """#)

        DocText("Not established here").docHeading(1).tocID("not-established-here")

        DocMarkdown(#"""
        `TarwinPanicRecovery` has run on the host and, as Embedded Swift, on
        emulated aarch64, x64 and rv64 machines (`recovery/LiveRecoveryProbe`, PN-057, PN-066):
        against real TRFS volumes and `tarwin-update`'s real reinstallation and
        restoration, but with a model train source, a model key chain, model
        boot-set and slot-state stores, a model secure
        element and, on the host, model diagnostic sources. In the probe the slots
        are ranges of the machine's RAM, not a storage device. The recovery boot
        set (`recovery/RecoveryBootSet`, PN-059) has been verified and entered by
        `tarboot` on emulated aarch64 and rv64 only, from memory the harness loaded
        it into, not from a recovery partition; the x64 chain now has its kernel entry and a q35 UEFI harness
        (`run-uefi.sh`, PN-076), but that harness still needs a host with the EDK
        II/Secure Boot/QEMU equipment named below and its evidence is emulator
        evidence. Its device parts remain the probe's models. On the aarch64 and
        rv64 SoC boot-set path `tarboot` hands over no panic record address (boot
        information offset 208 is zero and no map entry has the panic-record type);
        the x64 UEFI harness seeds canonical evidence at the region tarboot itself
        reserves, while the bare probe's harness states one directly. `RecoveryLink` has serial and USB CDC ACM implementations
        (`SerialRecoveryLink`, PN-056; `UsbCdcRecoveryLink`, PN-088), both polled.
        The serial implementation runs on QEMU's PL011 and 16550, whose lines lose
        and damage nothing and have no speed: damage, overrun and a real baud rate
        have been met only by the host tests' models. The USB function is behavioral
        model evidence only: no machine composition supplies a concrete USB device
        controller yet, no enumeration has run against a host kernel, and no physical
        USB cable or controller has carried recovery bytes. The probe's concrete `RecoveryMachine` and erase hardware
        remain test models. The package does now own the canonical
        `SecureElementEraseDevice` bridge (PN-083): it destroys keys through the
        secure-element destruction inventory while credential enrollment and
        user-data discard remain separate device components, but no production
        machine composition supplies those pinned custody objects or hardware
        registers yet. `TarwinRecoveryHost` and `tarwin-recover`
        have talked to the program on the same host (socket pairs, a Unix socket,
        a pseudoterminal) and to the probe through the emulator's serial port as a
        Unix socket: the serial path (`openRecoveryDevice` putting a terminal in
        raw mode at the speed asked) has carried exports and a restore through the
        host kernel's line discipline, but not over a physical serial port,
        and they have been built and run on Linux only. `BootDiagnosticSource` now
        uses the canonical bounded `DirectMapDiagnosticMemory` in the probe and in
        the freestanding embedded composition (PN-082); on the host its tests also
        use model memory. No production kernel composition has yet supplied the
        physical extent and direct-map base those machine values declare.
        `recovery/check-embedded.sh` (PN-055) compiles the module, the modules
        it joins and `RecoveryProgram` composed over a device's parts as
        no-allocation Embedded Swift for the three targets and links the result;
        that composition (`recovery/EmbeddedComposition`) leaves every device
        part as an undefined symbol and has never run; the probe is the
        composition that runs. The panic and recovery sources carry Swift's
        strict-memory-safety `unsafe` markings, and both their embedded objects and
        their kernel-profile lowerings compile with `-strict-memory-safety` and
        warnings as errors.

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
        critical-service supervision and the recovery rules have run only on the host
        against models; the critical-service entries are linked and host-tested but
        no production kernel composition calls them yet; the firmware error store in the hosted runs is a model of
        ERST, not a firmware's. On the hosted machine the kernel is the test's own
        composition, not the hosted kernel image, and the slot state is held by the
        test rather than by firmware storage. The panic entries have run on the host, in the probe and in the linked
        kernel (`tessera/build/tarwin-kernel`), whose `Panic.swift` defines the
        `tarwin_panic_platform_*` symbols: its `boot-check.sh <arch> <dir> - panic`
        faults, panics, writes the record, resets through firmware and finds the
        record on the next boot, on emulated aarch64 and rv64 by its README (not
        rerun here); on x64 that path is
        built and linked but not reached under the emulator. That kernel runs one
        processor, so no stop of other CPUs has run in it; it composes no watchdog,
        lockup detector, firmware error store, kernel log, trace rings or dump
        target, so its record is in RAM only with the cause as its log tail (its
        README lists these). It raises a kernel fault as `.kernelFault` from its
        own dispatch and does not use `TarwinPanicFaults`, which has run on the
        host only, against frames the tests lay out and read back through the
        ports' own frame views.
        The generic watchdog's previous-boot indication (PN-027) has not been
        seen set: sbsa-ref's reset clears it, so the probe proves only that it is
        not reported falsely there.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `swift test --filter TarwinPanicTests` (or one suite, for example
        `--filter HardwareWatchdogTests`) and
        `swift test --filter TarwinPanicEntryTests`,
        `swift test --filter TarwinWatchdogEntryTests` and
        `swift test --filter TarwinCriticalEntryTests` on the host;
        `check-embedded.sh` and `tests/check-kernel-profile.sh` for the three
        kernel targets; `tests/LivePanicProbe/run.sh` on the emulated machines;
        `swift test --filter HostedPanicTests` in `tests/HostedPanic` on the
        hosted machine.
        `swift test --filter TarwinPanicRecordTests` (including
        `KernelMemoryDumpTests` for memory-map ordering, overlap, direct-map and
        device-write behavior) and `check-embedded.sh` in `record/` for the record
        module.
        `swift test --filter TarwinPanicFaultsTests` (including
        `MachineCheckPanicTests` for fatal memory-error evidence conversion and
        `KernelTrapTableTests` for exact trap-table validation, lookup and scale),
        `check-embedded.sh` and `check-kernel-profile.sh` in `faults/` for the
        kernel-fault module.
        `swift test --filter TarwinPanicRecoveryTests` (including
        `RecoveryInspectTests` for exact diagnostic rendering,
        `RecoveryMemoryDeviceTests` for the memory-map device acceptance rule,
        `DirectMapDiagnosticsTests` for physical-map bounds and translation,
        `BootHandoffTests` for wire-level recovery-handoff admission across the
        compatibility train window and deep ownership refusals, and
        `SecureElementEraseTests` for canonical key-destruction custody) and
        `swift run -c release tarwin-recovery-bench` in `recovery/` for the recovery
        operations; `recovery/check-kernel-profile.sh` runs the §8.1 kernel-profile
        checker over the recovery program and every kernel module it joins (the
        diagnostics files outside tarwin-panic already had on main are listed in
        `recovery/kernel-profile.pending`, counted and reported, and any new one
        fails); `--filter RecoveryHostTests` there runs the host library and the
        `tarwin-recover` tool against the program, `--filter RecoverySerialTests`
        runs them over a pseudoterminal, `--filter SerialLinkTests` runs the serial
        link against models of both UARTs, `recovery/check-embedded.sh` compiles
        and links the recovery program as a kernel would for the three targets, and
        `recovery/LiveRecoveryProbe/run.sh [aarch64|x64|rv64]` runs it on the emulated
        machines against `tarwin-recover` (`RECOVERY_PROBE_SCRATCH` names a build
        directory for the host tools other than the package's own).
        `recovery/RecoveryBootSet/run.sh` builds a recovery boot set and boots it
        through `tarboot` on `aarch64` (the default) or `rv64` (it needs
        `qemu-system-aarch64` 8.2 or later, or `qemu-system-riscv64` 10.1 or later
        with SBI firmware `tarboot` accepts, `TARBOOT_SBI` naming another; `swtpm`,
        `python3` and an OpenSSL that signs ML-DSA-65; `QEMU` and `OPENSSL` name
        other binaries, `RECOVERY_SET_WORK` a directory to build in and keep).

        `recovery/RecoveryBootSet/run-uefi.sh` is the x64 UEFI chain (PN-076). It
        builds the same recovery kernel for x64, signs it both as the negative
        slot-A set and as `BOOT-RECOVERY`, puts the latter on a second NVMe recovery
        volume, and boots QEMU q35 through EDK II secure pflash, Secure Boot, the
        platform stand-in, tarboot and TPM state. The machine's serial port is a
        Unix stream socket with a QEMU logfile, the recovery device is a 1 GiB
        NVDIMM memory-backend file and tarboot's recovery decision is produced by
        monitor-injected Ctrl-R rather than by editing the boot chain. A separate
        seeding boot of the ordinary test kernel establishes the UEFI panic-record
        region; because guest RAM is itself a memory-backend file, the harness can
        write canonical `tarwin-recovery-bench` panic evidence at that exact region
        while the machine is off and reboot with the same variable store. The
        positive phase then checks status, byte-for-byte panic export, slot repair
        and restoration, credentialed erase, reinstall of the erased device, restart and the
        post-mortem device contents; the negative phase checks that the same kernel as slot A never
        serves. x64 `Entry.S` maps 32 GiB of physical address space because q35
        places high RAM and the NVDIMM above the low-memory hole; `x64/Machine.swift`
        discovers the NVDIMM as reserved write-back memory anywhere in that mapped
        span rather than assuming it lies below 4 GiB. The UEFI run needs
        `EDK2_CODE`, `EDK2_VARS`, `SECURE_BOOT_KEY` and `SECURE_BOOT_CERT` in the
        environment in addition to qemu-system-x86_64, swtpm, mtools, python3 and
        sbsign. It is harness evidence on an emulator, not physical-hardware
        acceptance, and the seeded record is not proof that a production kernel
        wrote one.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
