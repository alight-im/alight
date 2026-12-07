import DocKit

/// DocKit conversion of `AR-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-074 — The rv64 source of the hard-lockup check of section 30.2 rule 2 is a hardware…", path: "tarwin/decisions/ar/ar-074-the-rv64-source-of-the-hard-lockup-check-35d071be")
enum DecisionAR074TheRv64SourceOfTheHard35D071BE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 source of the hard-lockup check of section 30.2 rule 2 is a hardware `hpmcounter` whose overflow raises the local counter-overflow interrupt (`tarwin-arch-rv64/Sources/TarwinArchRv64/HardLockupSource.swift`: `Rv64LockupCounter`, `Rv64HardLockupSource`). (1) Discovery uses the mandatory SBI 2.0 PMU extension. Only logical counters backed by hpmcounter3...31 and 32 to 64 implemented bits are candidates: `cycle` and `instret` count cycles but have no Sscofpmf overflow bit. Discovery walks base-aligned windows of 64 logical counters because `counter_idx_mask` is one XLEN word; firmware counters at low logical indices therefore cannot hide a hardware counter above bit 63. Reference CPU cycles (hardware general event 10) are preferred because they are fixed-rate while unhalted; CPU cycles (event 1) are the fallback. Both events stop while the CPU clock is halted, so an idle or suspended hart is not woken merely to prove that it is healthy. Configuration requests supervisor-only counting; the SBI specification calls the mode filters hints, so firmware that cannot enforce them can only make the heartbeat early, never late. (2) The overflow interrupt is Tarwin's rv64 pseudo-NMI band by kernel-mask construction, not by architectural non-maskability: `Rv64OrdinaryInterruptMask` never clears sie bit 13, raises only the IMSIC threshold and leaves sstatus.SIE intact, while a raw full sstatus mask still holds every supervisor interrupt back. This supersedes AX-060's rv64 paragraph. A hart for which no overflow-capable counter configures has no source and remains covered by the neighbour timer. (3) `arm` starts the configured counter with the period's negation and only then opens sie.LCOFIE; the caller already has interrupts masked, so arming never closes an LCOFIE bit a profiler may be sharing for another counter. (4) In the shared overflow handler `claim` first requires both sip.LCOFIP and this counter's scountovf bit. It then stops the counter, clears sip.LCOFIP and starts the next whole period in that order, because Sscofpmf firmware reopens the counter's OF output only after the pending interrupt is acknowledged. Attribution is tri-state (`Rv64HardLockupClaim`): another owner's overflow, a re-armed watchdog heartbeat, or a watchdog heartbeat firmware could not stop or restart. `SBI_ERR_ALREADY_STOPPED` is the only stop error treated as a disarmed non-heartbeat; other stop or restart failures remain owned by the watchdog so a profiler cannot consume them. The overflow handler must still drain profiling overflow state in the same invocation, since LCOFIP is one architectural pending bit for every counter. The chosen logical counter itself is reserved from profiling composition. (5) `period(nanoseconds:countsPerSecond:)` is exact 64-bit arithmetic and refuses zero, sub-count and overflowing periods. Host tests model the SBI and Sscofpmf rules and measure 100,000 configurations in bounded time; no live overflow probe is claimed yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30.2 requires NMIs or pseudo-NMIs but does not name an rv64 source, and AX-060 concluded there was none because the interrupt remains architecturally maskable. RISC-V has no supervisor non-maskable interrupt, yet a pseudo-NMI is a kernel interrupt-band contract as well as a hardware fact: all Tarwin code paths that hold ordinary interrupts back use the architecture mask, which deliberately does not cover the local counter-overflow source. Counting unhalted cycles mirrors the x64 choice and avoids waking idle harts. Stopping before acknowledging follows the ordering Linux uses for Sscofpmf and prevents a counter that continues to overflow from racing the pending-bit clear. The reservation and shared-drain rules are composition decisions because the architecture package cannot own tarwin-trace's counter allocator, but without them one counter or one pending bit could be claimed by two independent owners.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2871, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
