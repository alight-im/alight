import DocKit

/// DocKit conversion of `RC-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-016 — Inside one compression batch, colder pages compress before warmer ones and frozen…", path: "tarwin/decisions/rc/rc-016-inside-one-compression-batch-colder-pages-compress-before-7c2fe0d0")
enum DecisionRC016InsideOneCompressionBatchColderPages7C2FE0D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Inside one compression batch, colder pages compress before warmer ones and frozen processes before unfrozen ones at equal age (`CompressionOrder`, `compressesBefore`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A batch cut short must have taken the coldest memory there was rather than the handiest. Section 11.1 makes frozen processes first in line for reclamation; applying that tie-break only inside equal coldness preserves the age evidence as the primary victim order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2964, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
