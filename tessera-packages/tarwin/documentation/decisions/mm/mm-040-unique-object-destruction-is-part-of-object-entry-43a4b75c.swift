import DocKit

/// DocKit conversion of `MM-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-040 — Unique object destruction is part of object-entry free: exact live backing ownership is…", path: "tarwin/decisions/mm/mm-040-unique-object-destruction-is-part-of-object-entry-43a4b75c")
enum DecisionMM040UniqueObjectDestructionIsPartOf43A4B75C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Unique object destruction is part of object-entry `free`: exact live backing ownership is validated first, the type destroy policy runs exactly once before the backing zeroes the bytes, and raw storage never invokes that policy. Small and large backings expose non-mutating ownership validation so a wrong-backing failure cannot leave a live but already-destroyed object.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 assigns unique-object destruction to `free(ptr)`, but both small and large frees zero storage immediately. Prevalidating exact ownership is the only ordering that lets destruction inspect live bytes without converting a backing mismatch into a half-destroyed live object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 631, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
