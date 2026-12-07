import DocKit

/// DocKit conversion of `LD-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-005 — Use standard RELR bitmap tagging in the relative table: an even word is one aligned…", path: "tarwin/decisions/ld/ld-005-use-standard-relr-bitmap-tagging-in-the-relative-eecd8715")
enum DecisionLD005UseStandardRelrBitmapTaggingInEECD8715 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Use standard RELR bitmap tagging in the relative table: an even word is one aligned slot; in an odd bitmap word bit zero is the tag and bit n selects the `(n - 1)`th of the next 63 eight-byte slots. The applier validates every slot, original word and addition before writing any slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 says RELR-style without fixing the bit layout or partial-write behavior; standard tagging removes encoding ambiguity, and validate-then-write prevents a partially relocated image after overflow.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 528, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
