import DocKit

/// DocKit conversion of `EX-180` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-180 — The completion is reserved on the caller's port as the last fallible step of the call…", path: "tarwin/decisions/ex/ex-180-the-completion-is-reserved-on-the-caller-s-5ddf5943")
enum DecisionEX180TheCompletionIsReservedOnThe5DDF5943 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The completion is reserved on the caller's port as the last fallible step of the call, under the caller's table lock, after every startup handle is proved movable and before any moves (`moveForLaunch`'s `admit`). A port that cannot take the reservation fails the call with `OutOfMemory` and nothing moves. Each launch is its own completion source (its request id with bit 63 set), so a port delivers launches in the order the Launcher answers them, not the order they were submitted. A process may have at most `KernelLaunchSpace.perProcess` unanswered launches (`QuotaExceeded` beyond); an empty pool is `OutOfMemory`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A port has no way to give back a reservation without a completion, so nothing may fail after it. A port orders the completions of one source, and launches are independent: one slow launch must not hold back the answers of later ones. The bound keeps one process from using up the pool.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 970, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
