import DocKit

/// DocKit conversion of `LD-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-087 — Validate binary-search-table location keys: every entry's first value, decoded under…", path: "tarwin/decisions/ld/ld-087-validate-binary-search-table-location-keys-every-entry-df98bcda")
enum DecisionLD087ValidateBinarySearchTableLocationKeysDF98BCDA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate binary-search-table location keys: every entry's first value, decoded under the table encoding with an absolute or pc-relative, non-indirect application, must lie inside an executable PT_LOAD memory extent of the image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The location key is the indexed function's address (TVISA §14.6.1); a key outside executable memory indexes no function, so the entry is meaningless regardless of ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1090, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
