import DocKit

/// DocKit conversion of `JT-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-009 — Process membership carries an immutable fixed-footprint term supplied at attachment.", path: "tarwin/decisions/jt/jt-009-process-membership-carries-an-immutable-fixed-footprint-101f3710")
enum DecisionJT009ProcessMembershipCarriesAnImmutableFixed101F3710 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process membership carries an immutable fixed-footprint term supplied at attachment. `ProcessExecution` supplies the exact complete storage of its preallocated thread-slot and handle-cell arrays; the job tree admits that footprint, population and the occupied member-registry charge in one ancestor walk, exposes the term on `ProcessKey`, refuses later footprint resizing below it and releases it only in the same detach that releases the variable process footprint.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts handles and other kernel memory held on a process's behalf, while these arrays exist for exactly the process lifetime even when their slots are empty. Treating only occupied slots as memory would undercount preallocated kernel storage; charging them through movable object ownership would tie them to the wrong lifetime. Atomic attachment prevents a process from being published with unaccounted backing or rolling back population accounting after attachment, and carrying the term in the never-reused membership key lets lifecycle publish the identical term without scanning task-space storage. Tests: `JobTreeTests.testFixedProcessBackingIsChargedAtomicallyAndReleasedAtDetach`, `ProcessTests.testPreallocatedThreadAndHandleBackingIsProcessFootprint`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 163, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
