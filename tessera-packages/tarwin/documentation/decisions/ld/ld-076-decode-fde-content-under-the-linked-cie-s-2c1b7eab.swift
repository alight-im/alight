import DocKit

/// DocKit conversion of `LD-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-076 — Decode FDE content under the linked CIE's pointer encoding: initial_location and…", path: "tarwin/decisions/ld/ld-076-decode-fde-content-under-the-linked-cie-s-2c1b7eab")
enum DecisionLD076DecodeFdeContentUnderTheLinked2C1B7EAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Decode FDE content under the linked CIE's pointer encoding: `initial_location` and `address_range` must both decode inside the FDE record extent using the encoding named by the CIE augmentation `R` letter (plain absptr when the CIE carries no `R`). The `z` augmentation data must also hold complete, decodable fields for the data-bearing letters `P`, `L` and `R` in letter order; letters without data (`S`, `T`, `B`, `G`) consume nothing and unrecognized letters end the walk because the length prefix exists to skip them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DWARF CFI defines FDE layout relative to its CIE: without decodable location and range fields an FDE cannot name any function extent, so the table entry is meaningless. TVISA §14.6.1 requires unwind entries for every function, which presumes decodable entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1079, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
