import DocKit

/// DocKit conversion of `PW-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-009 — Energy account slots carry an intrusive doubly linked list of the CPUs currently…", path: "tarwin/decisions/pw/pw-009-energy-account-slots-carry-an-intrusive-doubly-linked-105f833d")
enum DecisionPW009EnergyAccountSlotsCarryAnIntrusive105F833D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Energy account slots carry an intrusive doubly linked list of the CPUs currently charging that process plus counts of active CPU and driver-counter bindings. Sampling walks only the process's own CPU list and closing tests those counts directly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.5 requires per-process energy accounting but not its indexing. Battery queries and process teardown must stay constant in the number of unrelated CPUs and driver counters as machine capacity grows; fixed inverse indexes preserve that bound without heap allocation or a second ownership table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1103, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
