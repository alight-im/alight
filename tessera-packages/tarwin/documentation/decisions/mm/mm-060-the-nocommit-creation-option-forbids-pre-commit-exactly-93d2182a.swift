import DocKit

/// DocKit conversion of `MM-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-060 — The NoCommit creation option forbids pre-commit exactly: MemoryComposition bindings…", path: "tarwin/decisions/mm/mm-060-the-nocommit-creation-option-forbids-pre-commit-exactly-93d2182a")
enum DecisionMM060TheNocommitCreationOptionForbidsPre93D2182A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The NoCommit creation option forbids pre-commit exactly: MemoryComposition bindings carry the flag from creation, the commit path rejects any covered object bound NoCommit with BadState, and decommit stays valid because releasing backing never violates a reserve-only contract.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The option's only semantic force is at commit time, so the binding table — the composition's per-object option record — is where the flag belongs; the object mechanism itself never needs to know.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 651, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
