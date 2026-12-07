import DocKit

/// DocKit conversion of `LD-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-001 — Treat PT_TLS as one singular, nonempty template with file bytes no larger than memory…", path: "tarwin/decisions/ld/ld-001-treat-pt-tls-as-one-singular-nonempty-template-1d278564")
enum DecisionLD001TreatPtTlsAsOneSingular1D278564 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat `PT_TLS` as one singular, nonempty template with file bytes no larger than memory bytes and a nonzero power-of-two alignment. TLS records require it, and each symbol offset must lie inside its memory extent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.1 names the singular block and the wire format defines offsets within it; an absent, duplicated or empty block cannot contain those symbols.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 518, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
