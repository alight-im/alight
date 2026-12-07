import DocKit

/// DocKit conversion of `LD-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-090 — Correct the LD-076 augmentation-letter walk: only S and B are treated as dataless…", path: "tarwin/decisions/ld/ld-090-correct-the-ld-076-augmentation-letter-walk-only-7c474193")
enum DecisionLD090CorrectTheLd076AugmentationLetter7C474193 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Correct the LD-076 augmentation-letter walk: only `S` and `B` are treated as dataless letters; `T` and `G` have no documented dataless meaning in the DWARF exception-frame augmentation alphabet, so like every unrecognized letter they end the walk and leave remaining augmentation data structurally skipped by the length prefix.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LD-076 invented dataless meanings for `T` and `G`. Treating an unrecognized letter as dataless misaligns the data walk when the letter does carry data, producing false rejections; ending the walk instead under-validates but never rejects a valid image, matching the lane's treatment of implementation-defined encodings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1093, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
