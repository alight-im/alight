import DocKit

/// DocKit conversion of `TS-175` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-175 — Timer migration is exact ownership transfer, never cancel-and-rearm.", path: "tarwin/decisions/ts/ts-175-timer-migration-is-exact-ownership-transfer-never-cancel-55614fb4")
enum DecisionTS175TimerMigrationIsExactOwnershipTransfer55614FB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Timer migration is exact ownership transfer, never cancel-and-rearm. A queue exports the earliest timer only after a same-domain, same-clock-binding, wake-compatible destination with a free generation has accepted that exact record, and import carries the original deadline, already-computed window end, periodic period, cookie and wake-source mark without recomputing slack. Deep lane migration is bounded by caller-provided output storage, emits old-key-to-new-key evidence for owner remapping, republishes both deadline centers, and leaves comparator programming in a mutation-and-replan form.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        CPU offline and scheduler migration must not change time semantics as a side effect of moving ownership. Cancel-and-rearm would lose coalescing width, periodic phase, wake marks and cancellation evidence, while destructive export before acceptance could drop timers on a full or incompatible destination. Bounded key-remap evidence lets fixed-capacity timer objects and scheduler run queues migrate without allocation or hidden scans, and serialized center/comparator repair preserves the established deep timer rule that mutation and reprogramming compose as one operation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3102, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
