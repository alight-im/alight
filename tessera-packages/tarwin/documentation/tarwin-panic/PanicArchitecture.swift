import DocKit

/// Conceptual architecture of Tarwin panic capture, watchdog escalation,
/// lockup detection and panic-evidence validation.
@DocPage(title: "Tarwin panic architecture", path: "tarwin/panic/architecture")
enum PanicArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin treats a panic as evidence production, not as an uncontrolled stop. The kernel that can no longer continue writes a bounded, explicitly typed panic record into memory that survives the reset; the boot chain preserves that memory and tells the next kernel where it lies; the recovery kernel can export it to a trusted host without trusting the failed system volume. This page explains how the pieces fit together. The exact encoder and validator live in `tarwin-trace`; `tarwin-panic` owns the in-kernel capture surface, coordination policy, watchdog and lockup inputs and recovery behavior.
        """#)

        DocText("Capture and coordination").docHeading(1).tocID("capture")

        DocText(#"""
        `PanicCoordinator` is the single authority that turns panic inputs into one capture decision. Inputs are not all equal: an explicit kernel panic already has a cause and evidence; a watchdog expiry may mean the service loop stopped; a lockup report may describe one processor while other processors still run. The coordinator therefore owns ordering, first-failure precedence and the transition from reporting to capture. It is deliberately small and allocation-free so that panic paths do not depend on the allocator, scheduler or object lifetime rules that may already be broken.
        """#)

        DocText(#"""
        `PanicCaptureArea` is the memory contract beneath the coordinator. It is not a general buffer: it has a fixed maximum record size, a commit byte written last and layout rules that let the next boot distinguish a complete record from torn or stale bytes. Writers fill the body first and commit last. Readers validate the whole canonical evidence object rather than trusting the commit byte alone. This pairing is what makes a warm reset useful evidence rather than a race.
        """#)

        DocText(#"""
        `TarwinPanicRecord` is the kernel-facing identity of a captured panic: which cause class fired, which processor or service context was associated with it and which evidence bytes were committed. Host tools inspect the canonical form through `tarwin-panic-inspect` and the library validation entry points `readPanicEvidence` and `validatePanicRecordEvidence`. Test-only hex patterns are never acceptable as production panic evidence.
        """#)

        DocText("Invariant failure entries").docHeading(1).tocID("invariant-entries")

        DocText(#"""
        Detection and panic entry are separate responsibilities. An assertion mechanism proves that its own invariant failed; the allocator proves which object or free-list check it was evaluating; the debug lock-order validator proves which held and incoming lock classes close a cycle. Once that proof exists, however, none of those subsystems may invent its own panic sequence or evidence encoding. `TarwinPanicEntry` therefore exposes fixed linked-kernel symbols for those invariant failures: `tarwin_assertion_failed` and its healthy-path companion `tarwin_assert`, `tarwin_allocator_corruption` and `tarwin_lock_order_cycle`. Each enters the same single-owner panic sequence as an explicit `tarwinPanic` while preserving the subject fields §30.1 requires.
        """#)

        DocText(#"""
        The image kind remains part of the evidence. A lock-order cycle is the `TARWIN-P0004` debug-image panic only when the installed kernel is a debug image. On a release image there is no validator whose report can be trusted, so the same entry is unexpected-kernel-fault evidence rather than a false claim that lock-order validation existed. Assertion checks that pass return without touching panic state; failures never return.
        """#)

        DocText("Kernel trap-site tables").docHeading(1).tocID("trap-sites")

        DocText(#"""
        Assertions and deliberate fatal traps are machine instructions before they are panic causes. A trap frame alone can say only that the architecture reached a breakpoint, illegal-instruction or trap exception; the identity of the failure comes from the kernel image's `.tirtrap` section. `KernelTrapTable` is the canonical owner of that table in the panic package. It reads the exact TVISA format once at boot: a count, ordered eight-byte entries, zero padding and no trailing bytes. It also checks that the instruction at each registered program counter is exactly the architecture's encoding of the table entry's code, using the same aarch64, x64 and rv64 sequences as the user-image validator in `tarwin-loader`.
        """#)

        DocText(#"""
        The runtime lookup is deliberately narrow. Given one interrupted program counter it subtracts the image base, rejects offsets outside the table's u32 domain and binary-searches the validated entries without allocating. A nearby instruction is never a match, a malformed prefix is never trusted and an absent or corrupt table produces no cause rather than an invented one. This matters because the panic path cannot invoke the loader, scan memory or repair image metadata after the kernel has already trapped.
        """#)

        DocText("Fatal memory-error causes").docHeading(1).tocID("memory-errors")

        DocText(#"""
        Machine checks, Arm RAS memory-error exceptions and rv64 platform memory-error reports are not ordinary trap-frame faults. The architecture port first decides whether the error is survivable, confined to user memory, recoverable through a copy fixup or fatal to the kernel. Only the fatal outcome enters `TarwinPanicFaults`' machine-check conversion, and that conversion produces the `TARWIN-P0007` panic cause. Corrected accounting, diagnostic-only reports and user-contained poison never become kernel panics merely because hardware reported them.
        """#)

        DocText(#"""
        The conversion is evidence-preserving rather than uniform for its own sake. x64 carries IA32_MCi_STATUS, plus IA32_MCi_ADDR and IA32_MCi_MISC only when their valid bits prove them. aarch64 carries a valid normal RAS record's status and usable non-secure physical address, while continuation, proxy, malformed or absent records fall back to the exception syndrome that made the scan fatal. rv64 has no single architectural RAS register format, so the cause carries normalized severity, ownership and location evidence beside the platform's opaque syndrome. A missing physical address remains zero; recovery and host diagnosis must never be shown invented location evidence.
        """#)

        DocText("Kernel memory dumps").docHeading(1).tocID("kernel-dumps")

        DocText(#"""
        A debug-image memory dump is a controlled evidence transformation, not a blind copy of physical memory. `KernelDumpMemoryInventory` starts from tarboot's Appendix A.1 memory map and admits only ordinary kernel or handoff evidence: usable memory, ACPI-reclaimable memory, the boot set, boot information and the previous panic record. Firmware runtime memory, ACPI NVS, persistent memory, reserved memory and unusable memory stay outside the payload even when their bytes happen to be readable. The inventory validates overlap and address arithmetic before any device write, sorts without allocation in pinned scratch, carries each entry's type through that sort and coalesces adjacent evidence extents. Construction cost is proportional to the memory map being validated: spare pinned capacity beyond the required extent/type pairs is reserve capacity, not input, and is not initialized merely because it exists.
        """#)

        DocText(#"""
        The resulting extents are still not a licence to touch memory. The composition must declare the contiguous direct map through which the panic writer reads, and an extent outside that declaration makes the whole dump unreadable before the first block is written. `writePanicKernelMemoryDump` then delegates to `tarwin-debug-image`'s commit-last writer: there is one partition format, one CRC rule and one failure policy. This separation keeps memory-map provenance in the panic package and storage-format correctness with the debug-image format owner.
        """#)

        DocText("Watchdogs and lockups").docHeading(1).tocID("watchdogs")

        DocText(#"""
        A watchdog answers a narrower question than a panic cause: did a required service prove liveness inside its deadline? `PlatformWatchdog` abstracts the hardware or virtual watchdog. `WatchdogServicer` is the policy object that services it only while the protected service loop is making progress. The important design rule is that the watchdog is not serviced by interrupts or by a timer that can keep running while the watched work is frozen. Missed progress must lead to expiry; expiry must become panic or reset evidence through the platform contract.
        """#)

        DocText(#"""
        `LockupDetector` watches processor progress rather than service health. It is evidence-oriented: a lockup report carries which processor stopped making progress and what interprocessor evidence was observed. The detector must avoid cascading false positives when every processor is stopped by the same platform event, and must not allocate or block in the reporting path. Production wiring still belongs to the kernel's scheduler and interrupt owners; this package supplies the policy and evidence primitives those owners embed.
        """#)

        DocText(#"""
        The hard-lockup interrupt path is an attribution boundary before it is a detector call. An architectural performance-counter overflow, pseudo-NMI, profiler interrupt and panic-stop NMI can share one interrupt entry on real machines. `tarwin_watchdog_hard_interrupt` therefore asks the composition whether the interrupt is the watchdog source's heartbeat before running `checkHard`. A foreign overflow remains available to its owner and causes no lockup evidence; a watchdog overflow is consumed even if the counter cannot be restarted, because losing later heartbeats must never conceal a processor that is already stopped. CPU-local fixed entries arm and disarm the source so bring-up, offlining and power transitions have one linking contract while the architecture packages retain counter discovery and register programming.
        """#)

        DocText(#"""
        A hardware watchdog reset is deliberately outside the panic record: the machine reset because the kernel could not even complete panic capture. Where the watchdog hardware keeps a reset indication, the linked watchdog entries expose it through `tarwin_watchdog_take_reset_indication` exactly once as yes, no or unknown. Unknown is semantically different from no. The boot composition must preserve a known answer for recovery; losing that distinction would make the one reset with no panic record indistinguishable from an ordinary reboot.
        """#)

        DocText(#"""
        Firmware and register writes are evidence to be proved, not commands to be assumed successful. The x64 chipset watchdog's ACPI Watchdog Action Table is validated as a complete contract before a register is touched: structure, format revision, checksum, watchdog header length, exact entry extent, reserved bytes, action and instruction numbers, generic-address geometry, nonzero masks and nonwrapping addresses. Required reset, set-countdown and set-running actions must contain writes. The set-countdown action must also carry every countdown bit needed up to the firmware-declared maximum across the union of its write-countdown masks; otherwise a long timeout can silently become a short or constant count. Service performs the table's reset action and then believes query-running evidence when the table offers it: a reload written into stopped hardware is not a successful service.
        """#)

        DocText(#"""
        The watchdog header length is the length of the watchdog-specific header after ACPI's standard table header. A parser that always starts entries at the current format's byte 68 would misread a table whose header is legitimately larger, while treating trailing garbage as entries would conflate damage with extension. Tarwin therefore uses the declared length to find the first entry and requires the declared entries to fill the remaining table exactly. Unknown action numbers, instruction numbers or register geometries remain refusals: a half-understood firmware sequence is not a watchdog.
        """#)

        DocText(#"""
        The Arm generic watchdog has the same proof discipline at architectural scale. Its offset is the reset time, so start first proves that the watchdog really stopped, then writes the low half and reads it back before enabling; on the 48-bit revision the high half is written and read back as well. A mismatch refuses the start while the watchdog remains stopped. Enable, service and stop separately believe the control register they read back. This does not make broken hardware trustworthy; it prevents the driver from reporting a guard as armed when the register evidence says the requested timeout or running state was never established, and prevents a stuck running watchdog from having its countdown reprogrammed live.
        """#)

        DocText(#"""
        The Synopsys DesignWare APB watchdog used by many SoCs has a different but equally exact contract. Its component evidence decides whether the sixteen timeout selections are architectural powers of two or firmware-described counts, whether the response mode is hard-wired to interrupt-then-reset, whether the timeout register has a separate initial period, what count the counter can hold and, for a custom period table, the upper limits of its restart and initial period parameters. A nominal period that does not fit that counter or exceeds the component evidence is not a long timeout: loading it would truncate the countdown or describe hardware the SoC does not have, either of which could reset early. The driver therefore derives availability from the component's reset-count and upper-limit evidence rather than believing the firmware period table alone.
        """#)

        DocText(#"""
        Timeout programming is exact, not inheritance. The restart-period nibble is written with the chosen restart selection; when `WDT_DUAL_TOP` says an initial-period nibble exists, it is written with the chosen initial selection rather than preserving whatever firmware left behind. The fixed architectural table makes those the same index, the duplicated-nibble encoding Linux and U-Boot use. A custom dual-timeout instance supplies separate restart and initial tables because one index can mean different counts in the two periods, so the driver chooses the shortest covering index in each independently; only one initial count is credited because wrap behavior before the first kick is not proven. Reserved timeout-register bits are written zero and read back as zero. The driver's restart is issued once before enabling and once after enabling because implementations differ over whether a disabled counter takes the load; both restarts use the same period, so the sequence has one resulting countdown. A hard-wired longer period may be used, and hard-wired initial and restart selections may differ when both cover the policy. A shorter period, a programmable initial selection that does not take the write, unexpected timeout or parameter-register bits or an interrupt-first response that should have been programmable all refuse the start before the driver claims that the machine is guarded.
        """#)

        DocText("Boot-chain handoff").docHeading(1).tocID("handoff")

        DocText(#"""
        Panic capture is only useful if memory survives the reset and the next boot knows where to look. On UEFI tarboot reserves a fixed-size panic-record region before other loader allocations, remembers its base in a boot-services-only nonvolatile variable and passes a nonzero panic-record address in the boot information block when the region's commit byte is set. On SoC machines the reserved-memory device-tree node performs the same provenance role. The kernel does not scan memory for panic bytes; provenance comes from the boot chain.
        """#)

        DocText(#"""
        This design avoids two common failure modes. First, the next boot does not clear or reuse the record before diagnostics can read it. Second, a stale byte pattern in ordinary memory cannot masquerade as a panic: the address is declared by the boot chain and the bytes are validated as canonical evidence. A test harness that seeds panic evidence must therefore preserve both memory contents and boot-chain provenance, not merely write a file into a disk image.
        """#)

        DocText("Recovery relationship").docHeading(1).tocID("recovery-relationship")

        DocText(#"""
        Recovery consumes panic evidence but does not own its format. The recovery kernel implements `BootDiagnosticSource` through the memory map it was handed, exports the panic record when boot information names one and otherwise reports none. That separation is deliberate: recovery can run with minimal trust in the failed system, while the panic format remains owned by `tarwin-trace` and validated by the same code paths on device and host.
        """#)
    }
}
