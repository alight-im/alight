import DocKit

/// DocKit conversion of `TS-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-036 — Wake routing preflights run-queue import and deadline-cluster movement for every…", path: "tarwin/decisions/ts/ts-036-wake-routing-preflights-run-queue-import-and-deadline-2b682326")
enum DecisionTS036WakeRoutingPreflightsRunQueueImport2B682326 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake routing preflights run-queue import and deadline-cluster movement for every candidate before CPU ranking and excludes candidates that fail either check. After selection a sleeping thread's machine-frame ownership moves before queue export; queue import, ledger move and wake follow in that order. A suspended thread has no frame move. Failure before export leaves all queues and ledgers unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires wake-time CPU choice but not its multi-CPU transaction order. Preflighting every candidate prevents an admission failure from hiding the next legal placement; moving the frame before queue state and waking last avoids dispatching a thread whose execution state or deadline accounting has not moved.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 668, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
