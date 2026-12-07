import DocKit

/// DocKit conversion of `LT-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-011 — tessera.system events whose record layout LibTessera does not define (networkChanged's…", path: "tarwin/decisions/lt/lt-011-tessera-system-events-whose-record-layout-libtessera-does-a61afec8")
enum DecisionLT011TesseraSystemEventsWhoseRecordLayoutA61AFEC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tessera.system` events whose record layout LibTessera does not define (`networkChanged`'s NetworkSummary) are delivered as their raw body, and events with an unknown ordinal are reported as unknown rather than refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The summary's layout is not specified anywhere; inventing one would be wrong for every producer. Unknown events must not break an application built against an older library.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2183, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
