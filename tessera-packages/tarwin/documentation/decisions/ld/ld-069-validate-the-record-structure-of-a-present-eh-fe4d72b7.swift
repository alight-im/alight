import DocKit

/// DocKit conversion of `LD-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-069 — Validate the record structure of a present .eh_frame section during exception-table…", path: "tarwin/decisions/ld/ld-069-validate-the-record-structure-of-a-present-eh-fe4d72b7")
enum DecisionLD069ValidateTheRecordStructureOfAFE4D72B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the record structure of a present `.eh_frame` section during exception-table admission: length-prefixed records cover the section exactly, each nonzero length includes at least the four-byte CIE/FDE identifier word and fits inside the section, and a zero-length terminator is the section's final four bytes. CIE/FDE payload validation remains separate work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 makes `.eh_frame` DWARF Call Frame Information. DWARF CFI is a sequence of length-prefixed records; truncated, overhanging or post-terminator bytes are not CFI at all, so registering such a section as the image unwind table would hand malformed bytes to the unwinder even when the section is otherwise well placed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1049, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
