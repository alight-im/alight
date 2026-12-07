import DocKit

/// DocKit conversion of `TS-170` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-170 — Scheduler machine composition is ownership-preserving: SchedulerHeart, the SMP…", path: "tarwin/decisions/ts/ts-170-scheduler-machine-composition-is-ownership-preserving-2bde27a1")
enum DecisionTS170SchedulerMachineCompositionIsOwnershipPreserving2BDE27A1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scheduler machine composition is ownership-preserving: `SchedulerHeart`, the SMP topology/coordinator, every architecture-machine adapter and the lazy-vector adapter accept `SchedulerMachine & ~Copyable`, and adapters that own machine state are themselves noncopyable. A machine value is consumed at composition rather than copied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.3, 12.5 and 12.10 give the architecture machine exact frame, budget, donation and floating-point state transitions but do not choose Swift ownership for the boundary. Copying a machine or an accounting adapter could duplicate the ownership of a live frame, CPU-time run or lazy-vector release even when the underlying type is a handle today. Noncopyable composition makes duplication unrepresentable while still admitting copyable test and hosted machines. Tests: the scheduler package's composition tests now compile against the noncopyable boundary; behavior is covered by `CPUAccountingMachineTests`, `SchedulerEventTests` and `WorkIntervalAccountingMachineTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3084, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
