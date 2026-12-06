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

        DocText("Watchdogs and lockups").docHeading(1).tocID("watchdogs")

        DocText(#"""
        A watchdog answers a narrower question than a panic cause: did a required service prove liveness inside its deadline? `PlatformWatchdog` abstracts the hardware or virtual watchdog. `WatchdogServicer` is the policy object that services it only while the protected service loop is making progress. The important design rule is that the watchdog is not serviced by interrupts or by a timer that can keep running while the watched work is frozen. Missed progress must lead to expiry; expiry must become panic or reset evidence through the platform contract.
        """#)

        DocText(#"""
        `LockupDetector` watches processor progress rather than service health. It is evidence-oriented: a lockup report carries which processor stopped making progress and what interprocessor evidence was observed. The detector must avoid cascading false positives when every processor is stopped by the same platform event, and must not allocate or block in the reporting path. Production wiring still belongs to the kernel's scheduler and interrupt owners; this package supplies the policy and evidence primitives those owners embed.
        """#)

        DocText(#"""
        A hardware watchdog reset is deliberately outside the panic record: the machine reset because the kernel could not even complete panic capture. Where the watchdog hardware keeps a reset indication, the linked watchdog entries expose it through `tarwin_watchdog_take_reset_indication` exactly once as yes, no or unknown. Unknown is semantically different from no. The boot composition must preserve a known answer for recovery; losing that distinction would make the one reset with no panic record indistinguishable from an ordinary reboot.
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
