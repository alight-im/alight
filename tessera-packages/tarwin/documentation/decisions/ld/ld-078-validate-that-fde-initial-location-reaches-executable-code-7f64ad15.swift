import DocKit

/// DocKit conversion of `LD-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-078 — Validate that FDE initial_location reaches executable code: with an absolute or…", path: "tarwin/decisions/ld/ld-078-validate-that-fde-initial-location-reaches-executable-code-7f64ad15")
enum DecisionLD078ValidateThatFdeInitialLocationReaches7F64AD15 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate that FDE `initial_location` reaches executable code: with an absolute or pc-relative, non-indirect encoding, the decoded location must lie inside an executable PT_LOAD memory extent of the image. Other application bases pass structural validation only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.1 requires an unwind entry for every function; an entry whose location cannot name any executable byte of the image covers no function at all. The two forms whose runtime base is fixed by the format are validated; implementation-defined bases are not invented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1081, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
