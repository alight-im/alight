import DocKit

/// DocKit conversion of `LD-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-081 — Validate LSDA tables at every validated pointer target: call-site entries must decode…", path: "tarwin/decisions/ld/ld-081-validate-lsda-tables-at-every-validated-pointer-target-994bb37f")
enum DecisionLD081ValidateLsdaTablesAtEveryValidated994BB37F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate LSDA tables at every validated pointer target: call-site entries must decode inside `.tirlsda`, start offsets must be sorted and non-overlapping, and every entry's start and length must fit the function extent named by the FDE `address_range`; action entries must decode as paired SLEB128 fields and type-table entries as fixed 8-byte typeids, all inside the section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 requires sorted, non-overlapping call sites whose offsets are relative to the function's entry; an entry outside the function extent cannot describe a call in that function, and undecodable tables make cleanup semantics unknowable. Filter-table entries carry no count in the header, so their extent is validated only through action references, which remains future work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1084, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
