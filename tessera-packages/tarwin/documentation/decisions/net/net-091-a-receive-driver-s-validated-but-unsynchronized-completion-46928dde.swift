import DocKit

/// DocKit conversion of `NET-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-091 — A receive driver's validated-but-unsynchronized completion identifiers are…", path: "tarwin/decisions/net/net-091-a-receive-driver-s-validated-but-unsynchronized-completion-46928dde")
enum DecisionNET091AReceiveDriverSValidatedBut46928DDE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A receive driver's validated-but-unsynchronized completion identifiers are `RxCompletionRetries` (`tarwin-net/Sources/TarwinNet/RxCompletionRetries.swift`, compiled by `check-kernel-profile.sh`) in words the owner supplies: an open-addressed exact set of `(hardware queue, completion identifier)` pairs, bounded by the total number of posted receive slots and kept at most half full. A queue may hold several retries because completions can arrive out of order and every one continues to occupy its slot; inserting the same retry is idempotent, removal closes the probe run, every identifier value is representable, and a full table refuses only a pair not already held. `NetRxDriver` is now only the hosted owner of the table's words; a kernel composition sizes the table once from its queue geometry and uses it directly. `tests/TarwinNetTests/RxCompletionRetries.swift` covers several retries of one queue, equal identifiers on different queues, deletion across probe runs, capacity, invalid geometry and storage, extreme identifiers, and access cost with 4 and 1024 queues.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 requires a completed receive buffer to be synchronized before the stack consumes it, and a synchronization failure leaves the completion owned for retry rather than losing or revalidating it. The kernel profile (AC-008, NET-036) allows no dictionary. Because ring completion order is not the posting order, one retry word per queue is not enough: a later completion can fail synchronization while an earlier one is still waiting. Exact pair keys preserve every such completion, while the posted-slot bound makes the set fixed-size and its probes short.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the hosted dictionary (not expressible in the profile). Keep one retry per queue (a later out-of-order failure replaces the earlier one and that completion can never be retried). Store `id + 1` as the valid marker (would make one wire identifier unrepresentable). Scan the slots for a matching identifier (cost would grow with unrelated posted buffers). Revalidate the ring record on retry (the bridge rightly rejects a second receive of the same completion).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1991, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
