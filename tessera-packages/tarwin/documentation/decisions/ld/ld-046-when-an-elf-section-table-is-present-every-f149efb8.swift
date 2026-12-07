import DocKit

/// DocKit conversion of `LD-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-046 — When an ELF section table is present, every nonzero section other than the structural…", path: "tarwin/decisions/ld/ld-046-when-an-elf-section-table-is-present-every-f149efb8")
enum DecisionLD046WhenAnElfSectionTableIsF149EFB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When an ELF section table is present, every nonzero section other than the structural string-table section must use one exact Tessera native-image, `.note.tessera`, `.dynsym` or `.dynstr` name and must not duplicate that name.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.1 limits native-image sections to the TVISA §18.2 inventory, with Tarwin `.tirload`, the ELF representation of required Tessera notes and the native dynamic symbol table of TVISA §6.3 as structural additions; accepting arbitrary sections lets unsigned or malformed metadata ride inside an otherwise admitted image outside the specified format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1026, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
