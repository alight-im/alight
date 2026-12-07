import DocKit

/// DocKit conversion of `LT-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-002 — Argument words are sent in the order of the LibTessera call's parameters: a Buffer is…", path: "tarwin/decisions/lt/lt-002-argument-words-are-sent-in-the-order-of-22399c8f")
enum DecisionLT002ArgumentWordsAreSentInThe22399C8F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Argument words are sent in the order of the LibTessera call's parameters: a Buffer is two words (address, length), a fixed record is one pointer word, an array is pointer then count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        This is the order every kernel call provider decodes; the tests run each call through the kernel's dispatcher and providers so a disagreement fails.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2174, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
