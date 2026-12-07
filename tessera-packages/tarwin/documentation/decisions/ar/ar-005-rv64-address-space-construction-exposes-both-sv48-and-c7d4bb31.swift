import DocKit

/// DocKit conversion of `AR-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-005 — rv64 address-space construction exposes both Sv48 and Sv57 SATP encoders behind validation.", path: "tarwin/decisions/ar/ar-005-rv64-address-space-construction-exposes-both-sv48-and-c7d4bb31")
enum DecisionAR005Rv64AddressSpaceConstructionExposesBothC7D4BB31 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 address-space construction exposes both Sv48 and Sv57 SATP encoders behind validation. Sv48 is the mandatory baseline; Sv57 is accepted only as an explicitly selected optional mode with the same nonzero, 4-KiB-aligned, representable physical root requirements. Physical addresses are bounded by the architectural 56-bit PPN encoding, not by the 44-bit maximum PPN field.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin makes Sv48 mandatory and names Sv57 as optional in its translation-size table. Keeping Sv57 available as an opt-in mode preserves future hardware support without weakening uniformity validation. SATP's PPN field is bits 0...43, but that field stores the root page number after a 12-bit shift, so limiting the unshifted physical address below `1 << 44` would wrongly reject architecturally valid memory above 16 TiB.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1319, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
