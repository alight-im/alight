import DocKit

/// DocKit conversion of `TS-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-152 — KernelScheduler exports section 12.11 measurements through the platform boundary rather…", path: "tarwin/decisions/ts/ts-152-kernelscheduler-exports-section-12-11-measurements-through-afaf89cf")
enum DecisionTS152KernelschedulerExportsSection1211MeasurementsAFAF89CF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler` exports section 12.11 measurements through the platform boundary rather than owning meter storage: a composition that wraps a processor machine in `SchedulerTargetMachine` answers `KernelSchedulerPlatform.targetMeter(on:)`; `targetReport` reads one processor and `collectTargetMeasures` folds every meter into caller-pinned aggregate storage. Locked forms are for callers already serialized with the scheduler; unlocked forms take and release the scheduler lock. The preemption-off counters of section 12.9 remain the existing `processorCounts`/`counters` snapshots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.11 requires the measured latency targets to be exported read-only, but does not name the kernel-internal readout or storage owner. The meter itself is large and per-CPU, so the scheduler composition cannot copy it into a fixed kernel global; the machine adapter already writes it under the scheduler lock, making that lock the correct read serialization. Aggregation into caller-pinned storage preserves the no-allocation rule and lets a sysctl caller choose the lifetime of the aggregate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2489, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
