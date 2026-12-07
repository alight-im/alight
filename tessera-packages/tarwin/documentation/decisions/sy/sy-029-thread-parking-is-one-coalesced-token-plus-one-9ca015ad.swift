import DocKit

/// DocKit conversion of `SY-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-029 — Thread parking is one coalesced token plus one edge wait queue per parked thread.…", path: "tarwin/decisions/sy/sy-029-thread-parking-is-one-coalesced-token-plus-one-9ca015ad")
enum DecisionSY029ThreadParkingIsOneCoalescedToken9CA015AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thread parking is one coalesced token plus one edge wait queue per parked thread. `unpark` publishes the token before entering the wake critical section; admission consumes it inside the same queue gate, so whichever side of the gate comes first either observes the token or observes the sleeper. Timeout/cancellation that wins leaves a concurrently published token for the next park; one that loses consumes the wake token as notification. Duplicate unparks coalesce.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 gives wait/wake and Rust's surface maps `park` to it, but neither defines the unpark-before-park and unpark/timeout races. The token-then-gate ordering is the smallest rule that makes loss impossible without a fair lock or a retry loop, and retaining the token after a won timeout is the only interpretation in which a notification is not destroyed by a race it lost at the queue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2983, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
