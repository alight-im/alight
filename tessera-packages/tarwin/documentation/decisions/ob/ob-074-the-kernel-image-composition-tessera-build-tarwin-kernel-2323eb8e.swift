import DocKit

/// DocKit conversion of `OB-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-074 — The kernel image composition (tessera/build/tarwin-kernel/Sources/TarwinKernel/Observati…", path: "tarwin/decisions/ob/ob-074-the-kernel-image-composition-tessera-build-tarwin-kernel-2323eb8e")
enum DecisionOB074TheKernelImageCompositionTesseraBuild2323EB8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel image composition (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Observation.swift`) establishes the kernel log ring (256 entries, default level info) and the per-CPU trace rings (1,024 records) in the scheduler stage, in frames of the direct map, and keeps them unattended (OB-073) because it composes no logger or trace service. The stages write log lines; the context switch and the timer interrupt's entry and exit emit their section 28.2 events, timed by the scheduler's Monotonic clock, with their classes off unless the observation-probe variant turns them on (OB-033). The panic path logs the panic's section 35 diagnostic with the faulting PC and address, then captures the record with the rings' tails. `boot-check.sh <arch> <dir> - observe` boots that variant on QEMU: preemption between two threads, a kernel fault, a reset, and the next kernel reading the record: it publishes how many log entries, context-switch records and interrupt records the tails hold and whether the newest log entry is the diagnostic the record's cause names, and the check requires each. It passes on the aarch64 and rv64 machines.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires the tail of the kernel log and trace in the panic record; until now the image wrote the cause where the log tail goes and no trace. The scheduler stage is the first with a Monotonic clock, which section 28.2 requires of trace timestamps. Reading the record back in the next boot, rather than checking the rings before the panic, shows the bytes that survive are the ones a collector parses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 464, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
