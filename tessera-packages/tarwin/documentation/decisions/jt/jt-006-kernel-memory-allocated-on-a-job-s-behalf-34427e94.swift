import DocKit

/// DocKit conversion of `JT-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-006 — Kernel memory allocated on a job's behalf — the objects it owns and the fixed storage…", path: "tarwin/decisions/jt/jt-006-kernel-memory-allocated-on-a-job-s-behalf-34427e94")
enum DecisionJT006KernelMemoryAllocatedOnAJob34427E94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel memory allocated on a job's behalf — the objects it owns and the fixed storage their handles and registries occupy — is charged through `JobTree.chargeKernelMemory` as a per-job counter aggregated over the ancestry exactly like process footprint, consuming the same memory ceiling. Charging is atomic over the whole ancestor chain in overflow-free comparison form, refused for zero sizes and in killed subtrees; uncharging is the exact destruction-edge reversal and never depends on job state, so a killed or emptied job's objects still release their charges. Job removal is refused while any charge or footprint stands, and JobInfo `residentBytes` reports footprint plus charged kernel memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.1 makes the header's owning job exist "for accounting" and §13.13 counts kernel memory in the footprint a job is limited on, but the tree accounted only process memory reported by the memory manager. Charging object memory to processes instead would tie kernel-object lifetime to the creating process even though objects outlive it through handles held elsewhere; charging the owning job matches object lifetime exactly. The shared-ceiling check inside `resizeFootprint` keeps the total exact rather than letting either consumer treat the limit as its own. Tests: `JobTreeTests.testKernelMemoryChargesConsumeTheSameCeilingAsFootprintAtomically`, `testKernelMemoryOutlivesKillAndGatesJobRemovalExactly`, `testKernelMemoryChargingIsExactAtTheIntegerEdgeAndInJobInfo`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 218, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
