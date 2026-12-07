import DocKit

/// DocKit conversion of `LD-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-059 — Reject nonzero bytes in ELF identification indexes 9 through 15, the ELF64 EI_PAD reserved padding.", path: "tarwin/decisions/ld/ld-059-reject-nonzero-bytes-in-elf-identification-indexes-9-a987ba7d")
enum DecisionLD059RejectNonzeroBytesInElfIdentificationA987BA7D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reject nonzero bytes in ELF identification indexes 9 through 15, the ELF64 `EI_PAD` reserved padding. `EI_OSABI` and `EI_ABIVERSION` remain uninterpreted because the Tarwin wire contract does not assign them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE defines the native image as ELF64. ELF64 reserves the identification padding bytes and requires them to be zero; accepting nonzero padding admits bytes outside the ELF64 container while leaving every interpreted field unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1039, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
