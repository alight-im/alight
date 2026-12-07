import DocKit

/// DocKit conversion of `SY-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-030 — RequeuePlanCursor is the streaming classifier for Sync.requeue: the first matching…", path: "tarwin/decisions/sy/sy-030-requeueplancursor-is-the-streaming-classifier-for-sync-c89e6fbd")
enum DecisionSY030RequeueplancursorIsTheStreamingClassifierForC89E6FBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `RequeuePlanCursor` is the streaming classifier for `Sync.requeue`: the first matching physical waiters up to `wakeCount` are woken regardless of width, the next up to `requeueCount` are moved, object waiters never consume either selection, and only a 64-bit waiter inside that exact move selection constrains the target to 64-bit natural alignment. Validation is a separate preview pass, so incompatibility fails before any wake or move. `RequeueDonationCursor` samples the target PI owner once, lazily, only for the first moved 32-bit waiter and never for 64-bit waiters.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 and TW-039 fix donation transfer but not every width/count edge. Selection-order classification is the behavior the queue already needs; making it a fixed-size streaming rule keeps the operation one FIFO pass with no allocation and prevents an atomicity bug where an early waiter is woken before a later incompatible move is noticed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2984, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
