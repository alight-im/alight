import DocKit

/// Specification audit for §30, Panics, watchdogs and recovery. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 32524–33275.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§30 Panics, watchdogs and recovery — Partial", path: "tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery")
enum Section30PanicsWatchdogsAndRecoveryAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 32524–33275. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "32524-33275")
            .docAttribute("audit-source-sha256", "8396b74e24c56b693c3e97e1813fa1c1138a6d75387daf7c67b3be0f0281a7db")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16188; read, not run), §30.2. aarch64 gains
          a PMUv3 hard-lockup source: discovery of the highest implemented general
          counter, exact cycle-event/filter programming, bounded overflow periods,
          direct counter access and heartbeat attribution that distinguishes a rearmed
          watchdog overflow, a real overflow whose restart failed and another or
          spurious overflow. The watchdog detector, routing and panic composition
          remain separate; this is source mechanism evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "32526-32532")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15929 and 16002; read, not run), §30.2 with
          §34. The boot-chain evidence harness now validates the hard-lockup boot probe
          and CPU bring-up probe plans end to end as composition evidence. This checks
          that the probes the kernel expects are present and consistently wired; it is
          not a live hardware watchdog timeout, a physical panic-record capture or a
          reference-ISA recovery acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "32534-32539")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15789, PN-066 and PN-067; read, not
          run), §30.3 with §6.5 rule 4 and §6.6. x64 recovery evidence catches
          up with the other two architectures in two distinct forms. The live
          recovery probe is q35 firmware: a 4 MiB ROM whose reset page enters
          protected mode, copies the linked probe to RAM at 1 MiB, enters long
          mode with the first 4 GiB identity-mapped, speaks polled 16550 serial
          and resets through the chipset port. The recovery boot set also has an
          x64 kernel entry for tarboot's §6.6 handoff: before compiled code runs
          it maps the image at the drawn virtual base with code
          read-only/executable, constants read-only and data never executable,
          maps low physical memory, refuses five-level paging or malformed
          placement, publishes exception evidence and uses q35 reset/serial.
          Because q35 has no device tree reservation, the composition discovers
          the large write-back reserved handoff region instead of guessing an
          address. The live probe is emulated-machine evidence; the boot-set
          x64 half is entry and image-link evidence only — `run.sh` still
          accepts only aarch64 and rv64, and the README's later "there is no
          x64 entry" paragraph is stale against its own table. No physical
          x64 recovery boot ran. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "32541-32559")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15760, AR-074 and AR-075; read, not
          run), §30.2 rule 2. rv64 now discovers and programs an
          overflow-capable `hpmcounter` through the mandatory SBI 2.0 PMU
          extension, preferring reference unhalted cycles and falling back to
          ordinary cycles so a spinning hart still receives the local
          counter-overflow interrupt without waking an idle or clock-halted one.
          The interrupt is the rv64 pseudo-NMI band by construction: the kernel
          composition's ordinary mask leaves the stop IPI and sie bit 13
          deliverable while holding ordinary interrupts back, and the handler
          claim stops the exact counter, acknowledges LCOFIP in Sscofpmf order
          and re-arms the next whole period without consuming another profiler
          counter's overflow (`tarwin-arch-rv64/Sources/TarwinArchRv64/HardLockupSource.swift`,
          `InterruptMask.swift`). Host tests cover counter choice, fallback,
          period arithmetic, shared overflow ownership, disarming and restart
          refusal; no live overflow-interrupt probe is claimed. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "32561-32576")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15416, 15464 and 15526; read, not
          run), §30. The live recovery probe now runs on x64: QEMU's q35
          machine values, the 16550A at ports 0x3f8 to 0x3fd and the chipset
          reset control
          (`tarwin-panic/recovery/LiveRecoveryProbe/x64/Machine.swift`), with
          the probe's own boot assembly, and 15526 bounds the probe's memory to
          the machine's RAM. 15464 sizes the UEFI handoff maps for the
          panic-record pin so the pinned region survives the exit from boot
          services (the §6 entry). Read, not run: no probe execution is
          evidence here. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "32579-32588")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13390, PN-065; read, not run), §30.2 rules
          1 and 2. `installWatchdogEntry` now installs lockup detection even when
          `tarwin_watchdog_platform_maximum_timeout` is zero (no watchdog hardware)
          or too small for the policy timeout: the servicer is absent,
          `tarwin_watchdog_hardware_present` says so, arming fails truthfully and
          suspend/resume are vacuous, but soft/hard lockup detection is not lost
          with the hardware. This decouples two independent MUSTs as the section
          requires. The evidence remains the package's tests and live panic probe;
          no linked kernel composition installs the entries. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "32590-32598")

        DocMarkdown(#"""
        Package `tarwin-panic` (depends on kcore only; host tests
          `tarwin-panic/tests/TarwinPanicTests`, freestanding gate
          `tarwin-panic/check-embedded.sh`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "32600-32602")

        DocMarkdown(#"""
        §30.1: causes `tarwin-panic/Sources/TarwinPanic/PanicCause.swift`; stop
          other CPUs, write the record, reboot `PanicCoordinator.swift`
          (`PanicState`, `PanicPlatform`); capture area `CaptureArea.swift`. Earlier
          pieces remain in `tarwin-trace/Sources/TarwinTrace/Diagnostics.swift:48`
          and `PanicOrchestration.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "32603-32607")

        DocMarkdown(#"""
        §30.2 rule 1: servicing policy `Watchdog.swift` (`WatchdogServicer` over
          `PlatformWatchdog`); drivers in the same package for the
          chipset watchdog through ACPI WDAT (`ChipsetWatchdog.swift`), the Arm
          generic watchdog (`GenericWatchdog.swift`; also
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/GenericWatchdog.swift`)
          and an SoC's (`SoCWatchdog.swift`, DesignWare APB).
          Rule 2: soft and hard detectors with the 10 s and 20 s thresholds
          `Lockup.swift` (`LockupDetector`); classification also in
          `tarwin-time/Sources/TarwinTime/Counters.swift:72`. Rule 3: the kernel
          side of system-critical services (registration by the supervisor, loss,
          restart failure panics) `CriticalServices.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "32608-32618")

        DocMarkdown(#"""
        §30.3: the recovery session's rules (repair, reinstall, erase only after
          the credential is confirmed, what may be exported) `Recovery.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "32619-32620")

        DocMarkdown(#"""
        **Gaps:** nothing implements `PanicPlatform` or drives `WatchdogServicer`
          and `LockupDetector` from a timer, NMI or pseudo-NMI: no package outside
          `tarwin-panic` imports it and the linked kernel halts on every fault
          instead of panicking (§30.1 "stops other CPUs, writes the panic record
          … and reboots"). §30.2 rule 1: the watchdog drivers have run only
          against host models. Rule 3: no `tessera.init`. §30.3: there is no
          recovery boot set (see §6); `Recovery.swift` is its policy, not an image
          that can "repair or reinstall both slots". Since 2641 "reinstall" has
          its mechanism, `reinstallSlot` in `tarwin-update` (UP-032, §6); "repair"
          has none, and `Recovery.swift`'s session does not call `reinstallSlot`
          (`tarwin-panic/Package.swift` depends on `kcore` only).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "32621-32631")

        DocMarkdown(#"""
        At 2445: `tarwin-panic/tests/LivePanicProbe/run.sh` boots the package,
          kcore and the §28.4 record writer as Embedded Swift on QEMU's four-CPU
          `sbsa-ref` machine and runs §30.1 and §30.2 across four boots: watchdog
          servicing, a hard lockup found by a neighbour's timer interrupt, the
          stalled CPU stopped by pseudo-NMI, the record validated in RAM after the
          warm reset, a soft lockup, and a watchdog reset. This narrows the gap
          above to composition: the detectors and `PanicPlatform` are driven by the
          probe's own timer and interrupt code on aarch64 only, not by the linked
          kernel, and there is no x64 or rv64 run. Not rerun here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "32632-32640")

        DocMarkdown(#"""
        At 2499 the probe runs five boots and every panic in it goes through
          the `TarwinPanicEntry` entries, the probe defining the fourteen
          `tarwin_panic_platform_*` symbols
          (`tarwin-panic/tests/LivePanicProbe/Probe.swift`). The added boot
          overruns a buffer in a frame compiled with the stack protector
          (`ProtectedFrame.swift`): `__stack_chk_fail` reaches
          `tarwin_stack_check_failed` and the record carries `TARWIN-P0003`
          (§25.2, §30.1, TW-028) with the panicking CPU's own registers and
          backtrace. Rerun here at 2501 (`run.sh`, QEMU `sbsa-ref`, four CPUs):
          passed, printing the hard lockup found at 20,006 ms, the soft lockup at
          10,002 ms, the stack-guard panic and the watchdog reset 30,134 ms after
          the last service. The gap of the 2487 entry below is unchanged: at 2501
          the only definitions of `tarwin_panic_platform_*` are the probe's and
          the host tests' (`tests/TarwinPanicEntryTests/Support.swift`), and
          `build-kernel.sh` still lists neither panic module. The probe is aarch64
          only, and its stack guard is drawn from the counter, not from an entropy
          source (the package README, "Not established here").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "32641-32657")

        DocMarkdown(#"""
        At 2451: the hosted machine has the two halves a panic needs from a
          platform, `requestStop(excluding:)` and `forceStop(_:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Machine.swift:654`,
          AH-014), and a hardware watchdog with the member shapes of
          `PlatformWatchdog` (`Watchdog.swift`, AH-015). It does not conform to
          `PanicPlatform`; nothing joins it to `PanicCoordinator` yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "32659-32664")

        DocMarkdown(#"""
        At 2475: **Gap** (§30.2 rule 1, the chipset watchdog). A firmware
          WDAT whose timer period times its maximum count, in nanoseconds, does
          not fit 64 bits is accepted by `ChipsetWatchdog.make`
          (`tarwin-panic/Sources/TarwinPanic/ChipsetWatchdog.swift:105`; the check
          at `:132` is only that both are nonzero), and
          `maximumTimeoutNanoseconds` (`:258`) then multiplies them with trapping
          arithmetic; `WatchdogServicer` reads it (`Watchdog.swift:90`). Lines
          and finding rechecked at 2493. Found by
          the `panic` target of `conformance/fuzz` (its README, "Open findings")
          and confirmed here by reading the three lines.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "32665-32674")

        DocMarkdown(#"""
        At 2487: `TarwinPanicEntry`
          (`tarwin-panic/Sources/TarwinPanicEntry/PanicEntry.swift`) is the one
          panic instance meant for a kernel image: it defines
          `tarwin_stack_check_failed` (`:328`) and `tarwin_panic_stop` (`:344`)
          over `PanicCoordinator` and reaches the machine through
          `tarwin_panic_platform_*` symbols "which the kernel composition
          defines". **Gap:** the composition does not: no source outside
          `tarwin-panic` defines a `tarwin_panic_platform_*` symbol,
          `build-kernel.sh` compiles neither `TarwinPanic` nor `TarwinPanicEntry`,
          and the linked kernel's stack-check failure is still its own
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:254`).
          The first gap of this section stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "32675-32686")

        DocMarkdown(#"""
        At 2466: the hosted machine resets (`reset(_:)`,
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Reset.swift:148`,
          AH-019); a `HostedResetDomain` (`:37`) keeps a reserved memory region
          across a warm reset and zeroes it on a cold one, which is where §30.1's
          panic record would survive; `HostedPanicHardware` (`:186`, AH-020) has
          the members of `PanicPlatform` that need only the machine. **Gap:**
          neither type is named outside `tarwin-arch-hosted`, so the statement
          above stands: no hosted kernel panics through `PanicCoordinator`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "32687-32694")

        DocMarkdown(#"""
        At 2538 (decisions PN-035, PN-036): `tarwin-panic/tests/HostedPanic`, a
          package of its own, composes the panic sequence, the lockup detector and
          the watchdog servicer with the hosted machine, the §28.4 record writer
          and the §6.5 slot selector. Its five tests cover §30.2 items 1 and 2 and
          §30.1 on that machine: a hard lockup found by another CPU and recorded
          across the reset, a soft lockup found by the CPU's own timer, a kernel
          that stops scheduling reset by the watchdog, two CPUs failing at once
          leaving one record, and repeated panics on an unconfirmed slot falling
          back to the other slot
          (`tests/HostedPanic/Tests/HostedPanicTests/HostedPanicTests.swift:53`,
          `:93`, `:118`, `:141`, `:180`). So both hosted types are now named
          outside `tarwin-arch-hosted`, by a test composition; the hosted kernel
          (`tessera/build/tarwin-hosted`) still does not panic through
          `PanicCoordinator`. A Watchdog Action Table whose longest timeout does
          not fit 64 bits of nanoseconds is refused
          (`Sources/TarwinPanic/ChipsetWatchdog.swift`, `unrepresentableRange`).
          Not run for this audit.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "32695-32711")

        DocMarkdown(#"""
        Re-read clause by clause at 2604; nothing has moved since 2538. No
          source outside `tarwin-panic` defines a `tarwin_panic_platform_*`
          symbol, `build-kernel.sh` names no panic module, and the linked
          kernel's stack-check failure is still its own halt
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:297`),
          now also on the placed stacks of the memory stage. The only importers
          of `TarwinPanic` outside its package are the fuzz target and the
          diagnostic sites of `tarwin-trace/observe`. Every gap above stands:
          §30.1 (no panic in a kernel), §30.2 rules 1 to 3 (no watchdog serviced,
          no lockup detector driven, no `tessera.init`), §30.3 (no recovery boot
          set).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "32712-32722")

        DocMarkdown(#"""
        At 2620 (landed at 2607), §30.1 with §28.4: the live probe's panic
          record now takes its log tail and trace tail from the kernel log ring
          and the per-CPU trace rings, and the second boot checks them (the
          boot's entry, the panic's diagnostic report and the cause in the log;
          each CPU's events backwards from the panic in the trace;
          `tarwin-panic/README.md:56` to `:70`). The README's "Not established
          here" (`:116`) still says the log tail is only the encoded cause and
          that there is no trace tail; that paragraph is out of date with the
          steps above it. The probe remains an aarch64 test composition; the
          gaps of the 2604 re-read stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "32723-32732")

        DocMarkdown(#"""
        After 2607 (decision PN-039): what a composition's `publish` and
          `writeRecord` do with the capture area, the kernel log and the trace
          rings is one module, `tarwin-panic/record` (`TarwinPanicRecord`:
          `reportPanicCause`, `writePanicRecord`), instead of code inside each
          composition. The live probe and the hosted test kernel call it; its own
          tests (`record/Tests/TarwinPanicRecordTests`) cover the record's
          contents, full rings and small regions, and `record/check-embedded.sh`
          compiles it in no-allocation Embedded Swift for the three targets.
          **Gap:** it is not run through `tarwin-kernel-check` (the `tarwin-trace`
          functions it calls declare no context), and the linked kernel still
          defines no `tarwin_panic_platform_*`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "32734-32744")

        DocMarkdown(#"""
        At 2660 (PN-040), §30.1 and §30.2 rule 1: the live panic probe also
          runs on x64 (QEMU `q35`): the forced stop is the local APIC's NMI and
          the watchdog is the chipset's TCO timer, driven through a Watchdog
          Action Table. `tarwin-panic/README.md` ("Not established here") states
          the limits: the table is the probe's own, written as a firmware would,
          because the probe is that machine's firmware; there is no rv64 run;
          nothing ran on hardware. Not rerun here at 2679. The section's gaps
          stand: the linked kernel defines no `tarwin_panic_platform_*`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "32746-32753")

        DocMarkdown(#"""
        §30.1 at 2903 (PN-042, PN-043, folded at 2904): the nested package
          `tarwin-panic/faults` (`TarwinPanicFaults`) turns a port's saved
          kernel fault into the panic's cause and capture, reading the trap
          frame by the three ports' published offsets
          (`tarwin-panic/faults/Sources/TarwinPanicFaults/FaultFrame.swift`,
          `Aarch64.swift`, `X64.swift`, `Rv64.swift`). **Gap that stands:** no
          source outside the package names the module; the linked kernel still
          halts on any exception (Overall 1) until its composition lands
          (request #3537, in review at 2904, is titled as that composition and
          was not read).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "32755-32764")

        DocMarkdown(#"""
        **§30.1 composed in the linked kernel at 2983** (request #3537; read
          at 3028; decisions IM-011 to IM-025 of
          `tessera/build/tarwin-kernel`). This closes the gap the entries above
          repeat ("the linked kernel defines no `tarwin_panic_platform_*`",
          "the linked kernel halts on every fault"):
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "32765-32769")

        DocMarkdown(#"""
        `build-kernel.sh:100` and `:101` compile `TarwinPanic` and
            `TarwinPanicEntry` into the image, and
            `tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift`
            defines the fourteen `tarwin_panic_platform_*` symbols (`:155` to
            `:322`). `establishPanicPath` (`:74`) is called once the memory
            stage is reached (`Bootstrap.swift:258`); from then a kernel-mode
            exception on any of the three ports ends in `panicOnKernelFault`
            (`ArchAarch64.swift:245`, `ArchX64.swift:249`, `ArchRv64.swift:162`),
            which calls `tarwinPanic(.kernelFault(…))` (`Panic.swift:329`), and
            the end of the bootstrap is an assertion panic instead of a halt
            (`Bootstrap.swift:316`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "32770-32780")

        DocMarkdown(#"""
        Read against §30.1 ("A panic stops other CPUs, writes the panic
            record (section 28.4), and reboots") and §28.4 item 2: the record
            is written into the memory map's panic-record extent through the
            direct map (`write_record`, `Panic.swift:289`) and the machine is
            reset through the port (`reset`, `:319`). **Gaps that stand in the
            composition**, each stated by its README ("What is not composed
            yet"): no other CPU is stopped (`request_stop` and `force_stop` are
            empty: the composition runs one processor, so the record holds one
            CPU's registers, not "registers of every CPU"); no watchdog exists
            to extend (`extend_watchdog` is empty; §30.2 has nothing armed);
            the record's log tail is the published cause only and its trace
            tail is empty, so "the tail of the kernel log and trace" is not in
            it; the record goes to RAM only, never "to the firmware's
            persistent error store"; no kernel dump is written (§28.4 item 3,
            `write_kernel_dump` returns false); on x64 the reset is not made
            through the ACPI reset register and the record's time is zero where
            CPUID gives no TSC frequency. Of the causes §30.1 lists, a kernel
            fault and the bootstrap's closing assertion reach `tarwinPanic`;
            the others (lock-order cycle, tagging, allocator, stack protector,
            loss of a system-critical process) have no composed source, as
            their subsystems are not composed. "the logger service collects it
            at the next boot": the next boot finds the record
            (`Bootstrap.swift:286` to `:292` reads it to decide the probe); no
            logger service exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "32781-32804")

        DocMarkdown(#"""
        Evidence: read, not run here. The panic boot check
            (`tessera/build/tarwin-kernel/boot-check.sh <arch> <directory> -
            panic`, over a kernel built with `TARWIN_KERNEL_FAULT_PROBE=1`) is
            the run that shows this path; this audit started it for aarch64 at
            3564 and had no result when the entry was written, the machine's
            compile queue being full. The README of `tessera/build/tarwin-kernel`
            (`:25` to `:29`) says what the check passes on: the kernel faulted,
            panicked, wrote its record and reset through firmware, and the next
            boot found the record. This entry does not claim that result as
            its own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "32805-32814")

        DocMarkdown(#"""
        Overall item 1's "any exception halts" and item 4's list (no
            `TarwinPanic` in the module list) are superseded by this for the
            panic path; item 4's other modules (`TarwinUpdate`, `TarwinObserve`,
            `TarwinObserveSites`, `TarwinPowerCalls`, `TarwinProbeEntries`,
            `TarwinFirmware`, `TRFSBlock`, `TRFSCpuAes`) were looked for in
            the module list (`build-kernel.sh:96`, 46 modules) at 3028 and are
            still absent, so item 4 stands for sections 29, 27.3, 28.2, 19.1
            and 20.3.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "32815-32822")

        DocMarkdown(#"""
        **§30.3 has operations since 3081** (PN-044 to PN-048, package
          `tarwin-panic/recovery`, module `TarwinPanicRecovery`; folded at 3525;
          read, tests not run). Until then the section had rules
          (`RecoverySession`) and one mechanism (`tarwin-update`'s
          `reinstallSlot`). Clause by clause against "can repair or reinstall
          both slots, erase the device after confirming the user's credential,
          and export diagnostics":
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "32823-32829")

        DocMarkdown(#"""
        "repair": `repairSlot`
            (`recovery/Sources/TarwinPanicRecovery/Slots.swift:61`) reads the
            slot's boot set back, has the device's verifier authenticate it,
            holds its security version to the anti-rollback floor, then reads
            the whole system image under the root the boot set signs
            (`Scrub.swift`: every directory entry, every page of every file,
            every link target) and only then writes protected slot state: the
            slot active, unconfirmed, with a full set of tries, every write
            read back (PN-045, PN-046).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "32830-32838")

        DocMarkdown(#"""
        "reinstall": `reinstallSlot` (`Slots.swift`) runs
            `TarwinUpdate.reinstallSlot` under the session, refuses in the
            middle of an erase and reports the result to the session.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "32839-32841")

        DocMarkdown(#"""
        "erase the device after confirming the user's credential":
            `eraseDevice` (`Erase.swift`) gives the credential to the secure
            element and nowhere else, then runs the session's steps in order,
            keys first; a failed step stops there and `continueErase` retries
            it (PN-047).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "32842-32846")

        DocMarkdown(#"""
        "export diagnostics": `exportDiagnostics` (`Export.swift`) streams
            each permitted artifact with the SHA-256 of what was sent, one
            failure not costing the others, and leaves the panic record for
            the next normal boot's logger service (PN-048, §28.4).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "32847-32850")

        DocMarkdown(#"""
        **Gaps that stand:**
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "32851-32851")

        DocMarkdown(#"""
        Nothing outside the package's tests and its benchmark
            (`recovery/Sources/tarwin-recovery-bench`) names the module. The
            device-specific parts are protocols (`EraseDevice`,
            `DiagnosticSource`, `DiagnosticSink`, `SlotSystemInspector`) with
            test conformers only, and there is still no recovery boot set, no
            program in one, and no way a user's credential reaches a recovery
            kernel (no input or display path is composed).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "32852-32858")

        DocMarkdown(#"""
        Two repairs carry one name and are not joined. This `repairSlot`
            needs no train: it verifies in place and refuses a damaged slot,
            which "has to be reinstalled". `TarwinUpdate.repairSlot`
            (`tarwin-update/Sources/TarwinUpdate/RecoveryReinstall.swift:109`,
            UP-036, landed at 3037; section 29) takes a train from carried
            media, compares every sector and rewrites what differs. No source
            of `TarwinPanicRecovery` names `EspTrainSource`, `TrainDownload`,
            `restoreSlot` or the update package's `repairSlot`, so the
            train-based repair and the reinstall from carried media run
            outside the session's rules: `restoreSlot(from:repair:)` checks
            that the boot is recovery and the download complete, not that no
            erase is in progress, and reports nothing to the session. Which of
            the two "repair" of §30.3 means is not stated by the specification;
            each decision (PN-045, UP-036) gives its own reading.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "32859-32872")

        DocMarkdown(#"""
        "both slots": each operation takes one slot; nothing iterates the
            two or decides the order, which is left to the absent recovery
            program.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "32873-32875")

        DocMarkdown(#"""
        §30.3 at 3683 (PN-049, folded at 3717; read, tests not run). The
          second gap above ("Two repairs carry one name and are not joined") is
          closed for the session's rules: `restoreSlot`
          (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Restore.swift:43`
          from a completed download, `:88` fetching through a `TrainTransport`)
          runs `TarwinUpdate.restoreSlot` under the recovery session. It refuses
          in the middle of an erase before anything is fetched, refuses an
          incomplete download and a train begun or held for the other slot
          before any write, rebuilds unreadable slot state as a reinstallation
          does (PN-046), and reports a completed restoration to the session as
          a reinstallation. `repair: true` keeps what the slot already holds of
          the train (`TarwinUpdate.repairSlot`), `false` writes everything.
          Tests `recovery/Tests/TarwinPanicRecoveryTests/RestoreTests.swift`;
          the benchmark restores slots of growing size
          (`recovery/Sources/tarwin-recovery-bench/main.swift:305`). **Gaps
          that stand:** the first and third above (no recovery boot set or
          program, protocols with test conformers only, one slot a call), and
          the two operations still share the word: `repairSlot` verifies in
          place and needs no train, `restoreSlot(repair: true)` rewrites from
          one; the specification does not say which "repair" is.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "32876-32895")

        DocMarkdown(#"""
        The change of 3088 (`tarwin-panic/README.md`) restates, in the
          package's own words, what the entry on the composed panic path above
          records; read at 3525, no difference found.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "32896-32898")

        DocMarkdown(#"""
        Folded at 4111 (PN-050, the change of 3985; read, tests not run),
          §30.3: the gap "both slots" above is closed in the package.
          `recoverSlots`
          (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BothSlots.swift:125`)
          recovers both slots as one resumable operation, the active slot last,
          repairing first and restoring from the train what repair refuses, and
          one slot's failure does not stop the other's. **Gap that stands:** it
          has no caller outside its package's tests; the recovery program that
          would run it is still absent.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "32899-32907")

        DocMarkdown(#"""
        Folded at 4484 (PN-051 and PN-052, the change of 4444; read, the
          probe and the tests not run).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "32908-32909")

        DocMarkdown(#"""
        §30.3 ("export diagnostics"): `BootDiagnosticSource`
            (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BootDiagnostics.swift:47`)
            is a `DiagnosticSource` over the boot information block of Appendix
            A.1: the panic record from the block's panic-record address, taken
            only inside a memory-map entry of that type and exported only when
            a committed record validates there, and the measurement log from
            the block's event-log extent; the recovery log and the kernel dump
            are byte sources the composition supplies. Tests
            `recovery/Tests/TarwinPanicRecoveryTests/BootDiagnosticsTests.swift`.
            **Gap that stands:** `DiagnosticMemory`, the read of physical
            memory it works over, has no conformer outside the tests and the
            benchmark (`Sources/tarwin-recovery-bench/main.swift:512`), and no
            recovery program constructs the source.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "32910-32922")

        DocMarkdown(#"""
        §30.2 (the watchdog): the live probe now asks each machine's
            watchdog driver for the previous boot's reset indication on every
            boot and holds the answer to what the machine keeps
            (`tarwin-panic/tests/LivePanicProbe/Probe.swift:583`): yes on q35
            and on rv64 `virt`, no on aarch64 sbsa-ref
            (`watchdogKeepsResetIndication`, `x64/Machine.swift:73`,
            `rv64/Machine.swift:163`, `aarch64/Machine.swift:67`). So on the
            aarch64 machine a boot that followed a watchdog reset cannot be
            told from a cold boot by the driver; PN-051 states it as a property
            of that machine's reset domain.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "32923-32932")

        DocMarkdown(#"""
        Folded at 4705 (PN-053, the change of 4639; read, tests not run),
          §30.3 ("can repair or reinstall both slots, erase the device after
          confirming the user's credential, and export diagnostics"):
          `RecoveryProgram`
          (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Program.swift:62`)
          is what a recovery kernel runs. It serves a host over a `RecoveryLink`
          (`Link.swift:30`, an ordered byte stream) with six requests and no
          others (`status`, `recover`, `erase`, `continueErase`, `export`,
          `restart`), in frames with a CRC-32C; the host supplies train bytes,
          which go through `restoreSlot`'s authentication unchanged, and
          receives the artifacts, and `restart` is refused while an erase step
          is pending (`serve`, `:168`). The specification does not say how the
          recovery boot set is asked; the protocol is PN-053's choice, recorded
          in `tarwin-panic/decisions.md` and not in `docs/decisions.md` (§1.4
          rule 1). **Gaps that stand:** `RecoveryMachine` (`Program.swift:14`)
          and `RecoveryLink` have no conformer outside the tests and the
          benchmark (`Sources/tarwin-recovery-bench/Link.swift:15`, `:118`), no
          USB function or serial driver carries the link, no host tool speaks
          it, and no recovery boot set is built that runs the program.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "32934-32952")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 4943 (last at 2604;
          sources only, searched in every package and in `tessera/build`, not
          in tests, probes, the fuzz targets or `conformance/`; nothing run
          here). The specification's text of §30.1 and §30.2 rule 3 changed in
          this round (TW-044, see Corrections); quotations in the entries above
          are of the text before it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "32954-32959")

        DocMarkdown(#"""
        §30.1, the causes, one by one, by who raises them in the linked
            kernel (`tessera/build/tarwin-kernel`, the one image that panics
            through `PanicCoordinator`):
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "32960-32962")

        DocMarkdown(#"""
        "an unexpected kernel fault": `panicOnKernelFault`
              (`Sources/TarwinKernel/Panic.swift:326`), from the three ports'
              dispatch. Composed.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "32963-32965")

        DocMarkdown(#"""
        "a failed internal assertion": one site, the end of the bootstrap
              (`Bootstrap.swift:316`). No package's assertion reaches
              `tarwinPanic`: the only callers of it outside `tarwin-panic` are
              those two lines.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "32966-32969")

        DocMarkdown(#"""
        "the kernel's stack protector (`TARWIN-P0003`)": composed since
              the 3633 re-read of §25 (`Sources/TarwinKernelAsm/Platform.S:89`,
              `:173`, `:257` enter `tarwin_stack_check_failed`). The 3028 entry
              above, which lists the stack protector among the causes with "no
              composed source", is out of date on that one cause.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "32970-32974")

        DocMarkdown(#"""
        "a lock-order cycle on debug images": `enterOrPanic`
              (`tarwin-sync/Sources/TarwinSync/LockOrder.swift:218`) hands the
              cycle to a `report` closure "so the composition can write the
              `TARWIN-P0004` panic record before the trap". **Gap:** no source
              passes a `report`, and the image is built as `.release`
              (`Panic.swift:134`); no debug image is built.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "32975-32980")

        DocMarkdown(#"""
        "memory corruption detected by tagging, the allocator": no source
              outside `tarwin-panic` constructs `.tagCheck` or
              `.allocatorCorruption` of `PanicCause`
              (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:58`, `:60`);
              a tag-check fault is routed as a user fault by the aarch64 port
              and the page-fault entry, and the kernel heap is not composed
              (section 14). **Gap.**
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "32981-32987")

        DocMarkdown(#"""
        "a kernel trap (`TARWIN-P` codes, section 35)": `.kernelTrap`
              (`PanicCause.swift:54`) has no constructor outside the package.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "32988-32989")

        DocMarkdown(#"""
        "the loss of `tessera.init` or of a system-critical process that
              is not restarted": see rule 3 below. **Gap.**
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "32990-32991")

        DocMarkdown(#"""
        §13.10 rule 5 ("the system panics with a diagnostic") and §18.5
              (an uncorrectable error "in kernel memory it panics") name two
              more: `MemoryPressureMachine.panicMisconfigured`
              (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:181`) has no
              conformer outside the conformance guest, whose body is
              `fatalError()`, and `.criticalProcessJetsam` and
              `.uncorrectableMemoryError` (`PanicCause.swift:68`, `:74`) have
              no constructor outside the package.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "32992-32999")

        DocMarkdown(#"""
        §30.1 ("A panic stops other CPUs, writes the panic record (section
            28.4), and reboots"): as the 3028 entry records, line for line
            (`request_stop` `Panic.swift:256`, `force_stop` `:259`, both empty;
            `write_record` `:289`; `reset` `:319`). The image still runs one
            processor.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "33000-33004")

        DocMarkdown(#"""
        §30.1 ("Repeated panics on an unconfirmed slot exhaust its tries
            and fall back to the other slot"): the try is spent by tarboot's
            selection before the kernel is entered
            (`tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift:55`,
            section 6), so a panic needs to do nothing but reset. **Gap
            (evidence):** the sentence has run only on the hosted machine
            (`tarwin-panic/tests/HostedPanic`, the 2538 entry). The panic boot
            check (`tessera/build/tarwin-kernel/boot-check.sh`, mode `panic`)
            starts the kernel staged, without tarboot and without protected
            slot state, and no row of `conformance/e2e/boundaries.tsv` is a
            boot that panicked.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "33005-33015")

        DocMarkdown(#"""
        §30.2 rule 1 ("The kernel services the platform's hardware
            watchdog"): `WatchdogServicer`
            (`tarwin-panic/Sources/TarwinPanic/Watchdog.swift:79`) and the
            three drivers are constructed by no source outside the tests and
            the live probe; the linked kernel's `extend_watchdog` is empty
            (`Panic.swift:235`, "No watchdog is armed by this composition").
            **Gap that stands.** `SoCWatchdog` ("or the SoC's") has run on no
            machine, emulated or real: the rv64 probe's watchdog is a PCI
            6300ESB driven through `ChipsetWatchdog` (PN-041,
            `tarwin-panic/README.md:308` to `:313`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "33016-33025")

        DocMarkdown(#"""
        §30.2 rule 2 ("A soft-lockup detector flags a CPU that has not
            scheduled for 10 s; a hard-lockup detector using NMIs or
            pseudo-NMIs flags one that has not taken interrupts for 20 s. Both
            panic in release images"): `LockupDetector`
            (`Lockup.swift:90`; `noteScheduled` `:168`, `noteInterrupt` `:177`,
            `timerInterrupt` `:333`) has no caller outside the tests and the
            probe. `tarwin-sched` and `tarwin-time` name neither it nor a
            hook for it (`lockupCode`,
            `tarwin-time/Sources/TarwinTime/Counters.swift:78`, the second
            classification the first entry of this section records, is also
            uncalled). **Gap that stands.** "using NMIs or pseudo-NMIs" on
            rv64: the port's sources hold no forced stop
            (`tarwin-arch-rv64/Sources` names no non-maskable interrupt, no
            watchdog and no lockup; its stop is an interrupt a hart with
            sstatus.SIE clear does not take, AR-054, section 18). The rv64 live probe's forced stop is its own
            machine-mode shim, "not an SBI implementation's or the
            resumable-NMI extension" (`tarwin-panic/README.md:310`, PN-041).
            So a hart that masks interrupts can be found by a neighbour and
            cannot be stopped or captured by the port as it is. **Gap.**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "33026-33044")

        DocMarkdown(#"""
        The live probe has an rv64 machine since PN-041
            (`tarwin-panic/tests/LivePanicProbe/rv64`; QEMU `virt`), which the
            entries of 2445 and 2660 above ("there is no rv64 run") do not
            say. Its five boots are those of the other two machines
            (`tarwin-panic/README.md:72` to `:112`). Not run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "33045-33049")

        DocMarkdown(#"""
        §30.2 rule 3 ("`tessera.init` watches the system-critical
            services ... a service that cannot be restarted panics the
            system"): `CriticalServiceTable`
            (`tarwin-panic/Sources/TarwinPanic/CriticalServices.swift:76`;
            `registerSupervisor` `:122`, `register` `:135`, `processLost`
            `:170`, `restartFailed` `:211`, `poll` `:230`; PN-020: 30 s to
            register a replacement, the fifth loss within 5 minutes panics).
            **Gaps:**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "33050-33057")

        DocMarkdown(#"""
        No source outside the package's tests and the fuzz target
              constructs the table or calls one of the five. The process exit
              path (`tarwin-task/Sources/TarwinTaskCore/ProcessTermination.swift:116`)
              reports nothing about the band of the process that ended, and a
              job's `jetsamBand` (`tarwin-object/Sources/TarwinObject/JobTree.swift:10`)
              is read by no source of `tarwin-panic`: the table works on
              registrations by the supervisor, and "Only processes the kernel
              has flagged system-critical are reported here" (`:74`) has no
              kernel that flags.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "33058-33066")

        DocMarkdown(#"""
        `register` and `restartFailed` are what `tessera.init` would
              call, and no system call of §10 carries either (open question
              31).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "33067-33069")

        DocMarkdown(#"""
        No `tessera.init` exists as a program. The name is in the
              boot-set inventories and measurements (`tarboot`, `tarwin-boot`,
              `tessera/build/tarwin`), not in a source that starts or
              supervises a service.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "33070-33073")

        DocMarkdown(#"""
        §30.3: nothing moved since the fold of 4705. `RecoveryProgram`,
            `RecoveryMachine` and `RecoveryLink` are still named only by
            `tarwin-panic/recovery` and its benchmark
            (`recovery/Sources/tarwin-recovery-bench/Link.swift:15`, `:118`,
            `:170`); no recovery boot set is built. The workspace was synced
            to 5014 before this entry landed, and the change of 4975 (PN-054;
            read, tests not run) adds the other end of the link: library
            `TarwinRecoveryHost` (`RecoveryHost`,
            `tarwin-panic/recovery/Sources/TarwinRecoveryHost/Host.swift:67`)
            and the tool `tarwin-recover`, hosted Swift that makes the
            program's six requests from another machine. `RecoveryLink` gains
            one conformer, `FileDescriptorStream`
            (`TarwinRecoveryHost/Stream.swift:29`), a hosted file descriptor.
            The gap on the device stands: `RecoveryMachine` is conformed to
            only by the benchmark and the tests, and no boot set holds the
            program.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "33074-33089")

        DocMarkdown(#"""
        The decisions of this section (PN-001 to PN-053) are in
            `tarwin-panic/decisions.md` and none is in `docs/decisions.md`,
            which §1.4 rule 1 names as the place; the 4705 fold says it of
            PN-053 alone.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "33090-33093")

        DocMarkdown(#"""
        Status stays Partial: of the section's sentences the linked kernel
            performs the panic for three causes on one processor, writes the
            record to RAM and resets; no watchdog, no lockup detector, no
            supervision of services and no recovery boot set exists in an
            image.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "33094-33098")

        DocMarkdown(#"""
        Folded at 5719 (PN-055, the change of 5696; read, the gate and the
          tests not run), §30.3 ("The recovery boot set (section 6.5) can
          repair or reinstall both slots"):
          the recovery program is now compiled as a kernel would hold it.
          `tarwin-panic/recovery/check-embedded.sh` compiles
          `TarwinPanicRecovery` and the modules it joins as Embedded Swift
          without allocation for the three targets, then a composition of its
          own (`recovery/EmbeddedComposition/Composition.swift`:
          `RecoveryProgram` over `TrfsSlotImages`, `TrfsSlotVolumes`,
          `BootDiagnosticSource` and `NoCarriedTrains`, with the media, the key
          chain, the driver inventory, the stores, the secure element, physical
          memory and the link left as C symbols `recovery_gate_device_*`), and
          links it with unreferenced sections dropped: only those symbols, the
          C memory routines and the stack protector's may stay undefined, and
          the device symbols of repair, restoration, erase, export and the link
          must stay undefined, which shows the linker kept those paths. The
          serial path of `tarwin-recover` is tested over a pseudoterminal
          (`recovery/Tests/TarwinPanicRecoveryTests/SerialTests.swift`,
          `RecoverySerialTests`, four tests). `DiagnosticMemory` and
          `RecoveryMachine` each gain a conformer in that composition
          (`Composition.swift:196`, `:229`), which the decision says is "the
          check's, not an interface". **Gap that stands**, in the script's own
          words: "It does not build or boot a recovery kernel"; no recovery
          boot set exists and nothing implements the device symbols. PN-055 is
          in `tarwin-panic/decisions.md`, not in `docs/decisions.md`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "33100-33124")

        DocMarkdown(#"""
        Folded at 8572 (PN-056 to PN-058, the change of 8514; read,
          `SerialLinkTests` run here, 7 passed; `LiveRecoveryProbe/run.sh
          aarch64` run here: the status, the export, the repair and the
          restore of slot B passed their checks on the host, and the run was
          stopped after that, before the erase and the reinstall of both
          slots, the restore alone having taken 269 s on this machine),
          §30.3 ("The recovery boot set
          (section 6.5) can repair or reinstall both slots, erase the device
          after confirming the user's credential, and export diagnostics").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "33126-33134")

        DocMarkdown(#"""
        `RecoveryLink` has its first conformer that is a device:
            `SerialRecoveryLink`
            (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/SerialLink.swift`),
            polled, over an Arm PL011 (`PL011Port`) or a 16550
            (`NS16550Port`); PN-056. The specification names no transport for
            recovery, so this is the package's choice.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "33135-33140")

        DocMarkdown(#"""
        `recovery/LiveRecoveryProbe` (PN-057) runs `RecoveryProgram` as
            no-allocation Embedded Swift, bare on QEMU's `virt` (aarch64 at
            EL1, rv64 in M-mode), and drives it with the real
            `tarwin-recover` over the machine's serial port: status, export,
            a repair, a restore of a slot from its train, an erase with a
            wrong and then the right credential, a reinstall of both slots, a
            restart; what the device did is read out of the machine's memory
            and checked on the host. By its script this is every verb of
            §30.3 on a target,
            where the entries above had them against host models only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "33141-33150")

        DocMarkdown(#"""
        PN-058: recovery restores from a train's whole system image only,
            never a delta (TW-043's editions), since it cannot assume the
            device holds the snapshot a delta extends. Consistent with §29.1
            as corrected.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "33151-33154")

        DocMarkdown(#"""
        **Gaps that stand.** The probe is a program started bare, not a
            recovery boot set (§6.5 rule 4): no recovery kernel is built or
            booted, and the slots, device block and panic
            record are placed in RAM by the harness, not found on storage.
            The probe is in no entry of the host-suite registry (the entry
            "trace.panic-recovery", `Registry.swift:831`, runs the package's
            host tests). PN-056 to PN-058 are rows of
            `tarwin-panic/decisions.md` only. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "33155-33162")

        DocMarkdown(#"""
        Folded at 9247 (PN-059, the change of 9244; read, not run), §30.3
          ("The recovery boot set (section 6.5) can repair or reinstall both
          slots, erase the device after confirming the user's credential, and
          export diagnostics"). The recovery program is now the kernel of a
          boot set that a boot loader verifies and enters:
          `tarwin-panic/recovery/RecoveryBootSet` (`Kernel.swift`,
          `aarch64/Entry.S`, `aarch64/Machine.swift`, `build.sh`, `kernel.ld`,
          `run.sh`). `tarboot` verifies and measures the set and enters the
          kernel under §6.6; the entry maps the image at the virtual base
          `tarboot` drew before any compiled code runs, code read-only and
          executable, data writable and never executable, and stays at EL2;
          the kernel serves only when the block's slot is recovery
          (`Kernel.swift:37`) and otherwise stops, so the erase is not
          reachable from a normal slot. The composition under it is the
          probe's (`serveRecovery`, `LiveRecoveryProbe/Probe.swift`, PN-057).
          This supersedes "no recovery boot set is built", "no recovery
          kernel is built or booted" and "no recovery boot set exists" in
          this section's entries above, for aarch64 and for the boot path
          only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "33163-33181")

        DocMarkdown(#"""
        Not in the specification, chosen by PN-059: that the recovery
            kernel refuses to serve as slot A's or B's kernel, that it stays
            at EL2, and that an exception in it records its cause and stops
            the CPU. §6.5 and §30.3 state none; none contradicts them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "33182-33185")

        DocMarkdown(#"""
        **Gaps that stand** (`tarwin-panic/README.md:380` to `:392`,
            confirmed in the sources): aarch64 only, on QEMU, from memory the
            harness loaded and not from a recovery partition; the storage,
            key chain, secure element, boot-set and slot-state stores are the
            probe's models, so "reinstall both slots" and "erase the device"
            act on models; `tarboot` hands over no panic record address on
            that path; the link is a polled serial port. `run.sh` is in no
            entry of the host-suite registry. PN-059 is a row of
            `tarwin-panic/decisions.md` only. `run.sh` needs
            `qemu-system-aarch64` 8.2 or later; this machine's is 6.2, so it
            was not run here. The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "33186-33196")

        DocMarkdown(#"""
        Folded at 9959 (AX-060; read; `HardLockupSourceTests` run here, 6
          passed), §30.2 rule 2 ("a hard-lockup detector using NMIs or
          pseudo-NMIs flags one that has not taken interrupts for 20 s"). x64
          has a source for the NMI: `X64LockupCounter`
          (`tarwin-arch-x64/Sources/TarwinArchX64/HardLockupSource.swift:55`)
          chooses a performance counter from CPUID (Intel fixed counter 2,
          else 1; AMD counter 0), and `X64HardLockupSource` (`:152`) arms it
          with the local APIC's performance entry set to NMI (`arm`, `:224`,
          which reads every register back and answers false where a write
          did not take), answers in the NMI handler whether the NMI may be
          the counter's and rearms it (`claim`, `:295`), and stops it
          (`disarm`, `:271`). The tests model Intel, AMD and PerfMonV2
          counters and a processor that drops the writes, with a benchmark of
          the claim. **Gaps that stand:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "33198-33211")

        DocMarkdown(#"""
        No source outside the file and its tests names either type: no
            NMI handler calls `claim`, and `LockupDetector.checkHard` still
            has no caller outside `tarwin-panic`'s tests and probe. The
            linked kernel arms nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "33212-33215")

        DocMarkdown(#"""
        It has run on no processor, real or emulated: "no emulator
            available to the package's probes implements performance
            counters ... so there is no live probe yet" (AX-060).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "33216-33218")

        DocMarkdown(#"""
        Where a processor has no usable counter (`X64LockupCounter` is
            nil, or `arm` answers false) the CPU "has no NMI source and only
            its neighbour's timer checks it" (`TARWIN-CHANGES.md`), which is
            not a detector "using NMIs": under a hypervisor without a
            virtual PMU, x64 meets the rule no better than rv64 does.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "33219-33223")

        DocMarkdown(#"""
        rv64, as the entry on this rule above found and AX-060 point 6 now
            says in the decisions: "the supervisor ISA has no non-maskable
            interrupt", so a hart is checked by its neighbour's timer only.
            The specification's "NMIs or pseudo-NMIs" names no third means,
            and nothing records this as a deviation for rv64; it is a gap
            until the text allows it or the port has a forced interrupt
            (the resumable-NMI extension or an SBI call).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "33224-33230")

        DocMarkdown(#"""
        AX-060 point 5 gives the counter to the watchdog and takes it
            from the profiler of §28.3 ("while a source is armed every
            performance-counter interrupt of that CPU is an NMI"); no source
            of `tarwin-trace/counters` knows of the reservation, so the two
            would both program Intel fixed counter 2 or AMD counter 0 if both
            were composed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "33231-33236")

        DocMarkdown(#"""
        The status stays Partial.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "33237-33237")

        DocMarkdown(#"""
        Folded at 13119 (PN-063 and PN-064, the change of 13119; read, probe not
          run), §30.2 and §28.4. `TarwinWatchdogEntry`
          (`tarwin-panic/Sources/TarwinWatchdogEntry/WatchdogEntry.swift:5` to
          `:18`) is now the fixed-symbol composition module for the linked kernel's
          watchdog entries: one lockup detector and one hardware watchdog servicer
          are installed in caller-pinned storage (`:106` to `:147`), and scheduler,
          CPU-online/idle, timer-interrupt, hard-interrupt, watchdog-thread,
          suspend/resume and panic-extension paths are exported as
          `tarwin_watchdog_*` entries. Timer and hard-interrupt entries take the
          interrupted frame and hand it untouched to `tarwinPanic` for capture
          (`:207` to `:237`); `tarwin_watchdog_extend` gives the panic path one
          final service only while the watchdog was armed and deliberately does not
          re-arm it (`:323` to `:338`). The live panic probe now drives these same
          entries rather than parallel test-only detector/servicer objects
          (`tarwin-panic/tests/LivePanicProbe/Probe.swift:18` to `:25`, `:611` to
          `:628`). **Gaps:** no probe boot was run here; the probe remains a small
          test composition rather than the production kernel image; and watchdog
          platform integration in the linked kernel still needs composition
          evidence. §30 stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "33239-33257")

        DocMarkdown(#"""
        Folded at 15123 (IM-054, the change of 14662; read, tests not run),
          §30.1's reset after the panic record. The x64 composition validates
          the FADT reset register through `acpiResetRegister`: table chain and
          checksum, revision and length, the present flag, exactly one byte-wide
          byte-access register in system memory or system I/O, and no other
          address space (`tessera/build/tarwin-kernel/firmware/Sources/TarwinKernelFirmware/ACPITables.swift:201`
          to `:234`). During memory-stage setup a system-memory reset register
          is accepted only when it is outside ordinary usable memory ownership
          and is mapped once as device registers; a system-I/O register is kept
          as a port number (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift:246`
          to `:296`). The panic reset writes the validated byte before falling
          back to the legacy reset control and keyboard-controller sequence
          (`Panic.swift:414` to `:433`; `ArchX64.swift:507` to `:515`). Host
          tests build and corrupt the ACPI table chain. **Gaps:** no panic or
          reset was run on x64 hardware or QEMU here, machines without the FADT
          register still use the legacy sequence, and the panic path's other
          composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "33259-33275")

    }
}
