import DocKit

/// DocKit conversion of `LD-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-080 — Validate the LSDA header at every validated pointer target: version byte 1, terminate…", path: "tarwin/decisions/ld/ld-080-validate-the-lsda-header-at-every-validated-pointer-1e3cc0c7")
enum DecisionLD080ValidateTheLsdaHeaderAtEvery1E3CC0C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the LSDA header at every validated pointer target: version byte 1, terminate code kind in 0...2, zero reserved bytes, and three decodable ULEB128 table counts inside the `.tirlsda` section extent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 fixes the LSDA header layout exactly: version 1, a three-value terminate kind and reserved padding. A header that does not parse cannot describe any call-site table, so the function's cleanup semantics would be undefined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1083, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
