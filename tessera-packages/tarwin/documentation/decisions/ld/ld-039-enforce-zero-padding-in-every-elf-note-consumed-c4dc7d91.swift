import DocKit

/// DocKit conversion of `LD-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-039 — Enforce zero padding in every ELF note consumed by the Tessera wire profile: both…", path: "tarwin/decisions/ld/ld-039-enforce-zero-padding-in-every-elf-note-consumed-c4dc7d91")
enum DecisionLD039EnforceZeroPaddingInEveryElfC4DC7D91 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce zero padding in every ELF note consumed by the Tessera wire profile: both owner/name padding and descriptor padding must be zero, whether the note belongs to `Tessera` or another owner. Padding remains excluded from the descriptor extent and never becomes note evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE requires standard ELF note framing with zero padding. Accepting nonzero padding would let signed file bytes violate the exact wire shape while still producing the same structural notes, weakening canonical image evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1019, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
