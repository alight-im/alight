import DocKit

/// DocKit conversion of `LD-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-066 — When a .note.tessera section is present, validate it as the non-loaded ELF…", path: "tarwin/decisions/ld/ld-066-when-a-note-tessera-section-is-present-validate-62438888")
enum DecisionLD066WhenANoteTesseraSectionIs62438888 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When a `.note.tessera` section is present, validate it as the non-loaded ELF representation of the Tessera note bytes: SHT_NOTE, no flags, zero image address, nonempty, and exactly the file extent of one PT_NOTE program header. Absence remains valid because Tarwin defines the notes as PT_NOTE data rather than requiring a section header.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.1 places the Tessera notes in PT_NOTE and IMAGE-WIRE places them in non-loaded file pages. Admitting an allocated, substituted or partial `.note.tessera` section would let the section table claim note bytes that differ from the bytes the loader actually parses. Requiring exact correspondence is the narrowest reading; requiring the optional section itself would reject otherwise conforming images.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1046, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
