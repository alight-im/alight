import DocKit

/// DocKit conversion of `OB-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-052 — A counter narrower than 64 bits starts 2^31 events below its wrap and is folded and…", path: "tarwin/decisions/ob/ob-052-a-counter-narrower-than-64-bits-starts-2-7b841cf7")
enum DecisionOB052ACounterNarrowerThan64Bits7B841CF7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A counter narrower than 64 bits starts 2^31 events below its wrap and is folded and restarted at each overflow; a 64-bit one starts at zero. A sampling counter starts what is left of the session's period below its wrap: the period minus the events the session has counted past its last whole period, so a period runs on across context switches. One overflow of a sampling counter is one sample, whose call chain the interrupt handler records while the interrupted context is current. A unit whose overflow interrupt is not routed counts only on 64-bit counters and never samples. On aarch64 the unit is PMUv3: the cycle counter serves the first cycles session and event counters the rest, 64 bits wide from PMUv3p5; a kernel at EL2 counts itself with the NSH filter and always excludes EL1, where only guests run; EL0 access to the unit is disabled. On x64 the unit is Intel's architectural monitoring from version 2 (the fixed instruction and cycle counters first, then general counters, full-width writes where the CPU reports them) or AMD's core counters (extended addresses and the PerfMonV2 global registers where reported); without a status register an AMD counter that was started in the upper half of its range and reads in the lower half has overflowed. On rv64 counters are configured, started and stopped through the SBI performance monitoring extension with machine mode and guests always inhibited, read through their CSRs, and sampled only on `hpmcounter3` and up with Sscofpmf, because `cycle` and `instret` have no overflow flag.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 does not say how a total survives a counter's width or how sampling is driven. Starting below the wrap makes the difference from the start value right modulo the width with one fold per overflow, and the same code serves 32-, 48- and 64-bit counters. Restarting a period from scratch at each switch would leave a thread with short time slices unsampled. The per-architecture choices follow each unit's manual (Arm ARM D13, Intel SDM volume 3 chapter 20, AMD APM volume 2 13.2, SBI 2.0 chapter 11, Sscofpmf); a guest is not the kernel and firmware is not the system being measured, so neither is counted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 442, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
