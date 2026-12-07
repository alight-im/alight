import DocKit

/// DocKit conversion of `LD-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-050 — Validate every TLD1 runtime-table identifier during structural admission: the u16 value…", path: "tarwin/decisions/ld/ld-050-validate-every-tld1-runtime-table-identifier-during-61c2fb1d")
enum DecisionLD050ValidateEveryTld1RuntimeTableIdentifier61C2FB1D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate every TLD1 runtime-table identifier during structural admission: the `u16` value must be assigned in TVISA 26.11.1, including the strict binary128 forms and excluding reserved identifiers and the reserved `t = 3` mathematics slots. Development identifiers remain part of the recognized identifier space, while their resolution policy and target ABI/tag evidence remain caller-owned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §12.2 assigns runtime-entry identifiers and reserves every unlisted value; Tarwin §7.3 defines the runtime table as records for used entry identifiers. Admitting a reserved identifier as structurally valid would let malformed signed loader records reach runtime resolution instead of rejecting the image at its exact wire boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1030, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
