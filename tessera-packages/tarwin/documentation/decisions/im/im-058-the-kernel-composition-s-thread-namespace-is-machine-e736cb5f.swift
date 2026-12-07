import DocKit

/// DocKit conversion of `IM-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-058 — The kernel composition's thread namespace is machine-wide: one table of 64…", path: "tarwin/decisions/im/im-058-the-kernel-composition-s-thread-namespace-is-machine-e736cb5f")
enum DecisionIM058TheKernelCompositionSThreadNamespaceE736CB5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel composition's thread namespace is machine-wide: one table of 64 kernel-thread slots (`Scheduler.swift`), each holding the `TarwinSchedKernel` record, the machine-context storage and the stack top, with thread zero reserved for each processor's idle context as the scheduler contract asks. Threads migrate under the placement coordinator like any other's, so the per-processor thread identifier namespaces the first composition used cannot name a thread. Stack-table owners are 1 for the bootstrap's first thread, 2 through 65 for the processors' idle stacks and 66 through 129 for table slots. Until the firmware model's topology is composed, the scheduler is told of one uniform cluster: cluster 0, capacity 1000, no efficiency split, no isolated siblings.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 makes thread placement the coordinator's machine-wide decision, so a thread can never be named by (processor, index) once balancing exists. The uniform-cluster description is the fail-safe first reading of section 12.6: nothing the scheduler decides with it is wrong on homogeneous machines, and heterogeneous topology arrives with the firmware model rather than being guessed from processor order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3056, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
