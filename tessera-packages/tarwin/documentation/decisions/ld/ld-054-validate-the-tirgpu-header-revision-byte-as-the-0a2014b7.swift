import DocKit

/// DocKit conversion of `LD-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-054 — Validate the .tirgpu header revision byte as the zero TVISA encoding revision whenever…", path: "tarwin/decisions/ld/ld-054-validate-the-tirgpu-header-revision-byte-as-the-0a2014b7")
enum DecisionLD054ValidateTheTirgpuHeaderRevisionByte0A2014B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the `.tirgpu` header revision byte as the zero TVISA encoding revision whenever a GPU section is present, independently of GPU entry or binary count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §22.7 places a version revision byte in the exact `.tirgpu` header, and the only current TVISA encoding revision is zero. A nonzero revision is not a native image of this TVISA encoding and cannot be admitted merely because no GPU binary records are interpreted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1034, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
