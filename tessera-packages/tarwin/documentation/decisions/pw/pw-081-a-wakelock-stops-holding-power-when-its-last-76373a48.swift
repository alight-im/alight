import DocKit

/// DocKit conversion of `PW-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-081 — A WakeLock stops holding power when its last closeable handle closes or its last…", path: "tarwin/decisions/pw/pw-081-a-wakelock-stops-holding-power-when-its-last-76373a48")
enum DecisionPW081AWakelockStopsHoldingPowerWhen76373A48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A WakeLock stops holding power when its last closeable handle closes or its last reference goes, whichever is first, and both are deferred: `lastHandleClosed` and `destroy` only queue the object under a leaf lock, and the next entry that takes the power lock (or `settle`, which the kernel calls after a call that closed handles) releases the lock in the table. A destroyed object's slot returns to the pool only after the object space's read-epoch grace period (`reclaim`). The object pool is separate from the table and at least as large.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hooks run under the closing process's handle-table lock, and an acquisition takes that lock while holding the power lock, so releasing in the hook would invert the order. The table recycles a lock's slot at once, but a header may still be read by a handle lookup that began before the close, so the two cannot share a slot. Until `settle` runs, suspend admission sees the lock as held, which errs toward staying awake.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1865, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
