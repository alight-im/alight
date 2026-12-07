import DocKit

/// DocKit conversion of `AH-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-041 — The hosted performance monitoring unit as registers (PerformanceUnit.swift, section…", path: "tarwin/decisions/ah/ah-041-the-hosted-performance-monitoring-unit-as-registers-4f26e582")
enum DecisionAH041TheHostedPerformanceMonitoringUnitAs4F26E582 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted performance monitoring unit as registers (`PerformanceUnit.swift`, section 28.3). `installPerformanceUnit` says what a CPU's unit is: up to eight counters, each 8 to 64 bits wide and able to count a stated set of events (a fixed-function counter counts one), whether a counter can interrupt on overflow, and an optional statistical profiling extension; a CPU never told has eight 64-bit counters of any event, overflow interrupts and no extension. `HostedPerformanceUnit` drives the calling CPU's unit with the members of tarwin-trace's `CounterHardware` (`slots`, `width`, `claim`, `start`, `stop`, `read`, `overflowed`, `release`, `detachSampling`, `endSampling`, `sampled`, `takeSample`), taking the event, filter and period as values and returning `HostedPreciseSample`, so the conformance in tarwin-trace is a wrapper that converts the selection and the sample. A counter wraps within its width and sets an overflow status bit, which `overflowed` reads and clears; loading a value with `start` does not clear it. The extension samples executed instructions only, for one session at a time, at the session's period, in the modes the slot counts in; the instructions of a `HostedExecution` that gives a `pc` are 4 bytes apart, and every instruction of a stretch has the stretch's data address and latency. It holds a fixed number of records: with the buffer full it goes on counting its interval and counts what it could not record (`droppedSampleCount`). Overflow and extension share the non-maskable `.performance` interrupt, raised when either starts asserting and not again until the kernel has acknowledged it (`overflowed`, `sampled`). The events `branchMisses`, `cacheReferences` and `cacheMisses` were added for both views; the unit has no raw event numbers of its own, so a raw selection is one the hosted unit cannot count. `programPerformanceCounter` (AH-027) uses the same counters, only those the unit has that can count the event.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 names counter multiplexing and statistical profiling "where present" without fixing a hardware interface; tarwin-trace's `CounterHardware` is the kernel's boundary, and a hosted unit with configurable widths, fixed counters and an extension lets its multiplexing, wrap handling and precise sampling run in host tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2049, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
