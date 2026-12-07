import DocKit

/// DocKit conversion of `MM-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-087 — Dynamic Memory.map validates the source handle, required rights and source extent…", path: "tarwin/decisions/mm/mm-087-dynamic-memory-map-validates-the-source-handle-required-e10511df")
enum DecisionMM087DynamicMemoryMapValidatesTheSourceE10511DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Dynamic `Memory.map` validates the source handle, required rights and source extent before searching for address space. A retained file backing is released if placement fails before its mapping object is created.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A placement failure must not mask an invalid handle, insufficient authority or an out-of-range object window, and every successful file-backing acquisition needs a matching release on failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 807, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
