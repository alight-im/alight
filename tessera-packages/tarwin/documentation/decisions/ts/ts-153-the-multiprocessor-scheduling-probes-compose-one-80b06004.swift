import DocKit

/// DocKit conversion of `TS-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-153 — The multiprocessor scheduling probes compose one SchedulerTargetMeter per processor and…", path: "tarwin/decisions/ts/ts-153-the-multiprocessor-scheduling-probes-compose-one-80b06004")
enum DecisionTS153TheMultiprocessorSchedulingProbesComposeOne80B06004 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multiprocessor scheduling probes compose one `SchedulerTargetMeter` per processor and one separate aggregate meter, answer `KernelSchedulerPlatform.targetMeter(on:)` with the per-processor handle and fold the four meters through `collectTargetMeasuresLocked` at the end of the scenario. Every probe thread is treated as belonging to one kernel process, so the probe's thread-switch measurements exercise the within-process distribution and expect no between-process samples.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.11's target readout had host tests but no on-target composition evidence. The probes already run the production SMP scheduler on QEMU with pinned arena storage; giving each processor its own meter there proves the machine wrapper, platform hook and locked aggregation on the same concurrent wake, migration, deadline and preemption workload without adding allocation or a second synchronization order. The probe has no user processes, so a single process is the only truthful classification its switches can have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2490, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
