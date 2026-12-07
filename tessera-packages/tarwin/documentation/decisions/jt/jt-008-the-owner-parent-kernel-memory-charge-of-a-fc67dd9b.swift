import DocKit

/// DocKit conversion of `JT-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-008 — The owner-parent kernel-memory charge of a registered child job includes both its…", path: "tarwin/decisions/jt/jt-008-the-owner-parent-kernel-memory-charge-of-a-fc67dd9b")
enum DecisionJT008TheOwnerParentKernelMemoryChargeFC67DD9B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The owner-parent kernel-memory charge of a registered child job includes both its occupied `JobNode` registry slot and its `ObjectHeader`. The whole charge is admitted at the pre-publication registration edge and reversed inside `remove`, the job object's destruction edge. The kernel-owned root job remains uncharged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.1 makes the object header's owning job its accounting owner and §13.13 counts objects in the kernel memory charged to that job. JT-007 covered only registry occupation, leaving the fixed header itself unaccounted even though it lives for exactly the object's lifetime. Registration is the latest edge before the child can be observed, so charging there is atomic for every observer while creation failure still destroys the unpublished object; `remove` is the matching exact lifetime edge because charged memory already prevents removal before destruction. Test: `JobTreeTests.testChildJobAdmissionBoundaryIncludesTheObjectHeader`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 175, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
