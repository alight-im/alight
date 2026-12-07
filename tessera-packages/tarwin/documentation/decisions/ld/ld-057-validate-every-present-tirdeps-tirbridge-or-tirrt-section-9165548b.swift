import DocKit

/// DocKit conversion of `LD-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-057 — Validate every present .tirdeps, .tirbridge or .tirrt section as an ordinary nonempty…", path: "tarwin/decisions/ld/ld-057-validate-every-present-tirdeps-tirbridge-or-tirrt-section-9165548b")
enum DecisionLD057ValidateEveryPresentTirdepsTirbridgeOr9165548B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate every present `.tirdeps`, `.tirbridge` or `.tirrt` section as an ordinary nonempty non-loaded ELF section: SHT_PROGBITS, no section flags, with its file extent outside ELF structural tables, program headers, PT_NOTE data and PT_LOAD extents. Their byte contents remain pass-through because the specifications do not yet define those record encodings.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §18.2 places `.tirdeps`, `.tirbridge` and `.tirrt` in the exact non-loaded portion of the native-image section layout. Admitting allocated, loaded or malformed section headers lets bytes violate the specified native layout even when their contents are not interpreted yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1037, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
