import DocKit

/// DocKit conversion of `IP-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-077 — The asynchronous Channel.call transactions of the native kernel's channel ends are kept…", path: "tarwin/decisions/ip/ip-077-the-asynchronous-channel-call-transactions-of-the-native-c8ad1df6")
enum DecisionIP077TheAsynchronousChannelCallTransactionsOfC8AD1DF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The asynchronous `Channel.call` transactions of the native kernel's channel ends are kept by `KernelCallSpace` (`tarwin-ipc/kernel`). An end with calls outstanding holds one `ChannelCallTable` from a fixed pool, taken with its first call and returned with its last; the table is found from the end's index in the channel space (`KernelChannelSpace.end(of:)`, one load). Every operation on an end's calls runs under the lock of that end's pair. The call that expires next is found through a binary heap of the tables in use keyed by each table's earliest deadline; `nextDeadline` is one atomic load for the kernel's timer, and `expire(now:limit:ended:)` locks one pair at a time (`KernelChannelSpace.withPair(end:)`) and hands each due call to the caller under that lock. A call beyond an end's table or beyond the pool is refused with `ShouldWait`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 rule 2 and §16.5 give an asynchronous call a reply, a deadline, a cancellation and a peer close, of which exactly one ends it; the spec does not say where the transactions live. Sizing the pool by ends with calls in flight instead of by channels keeps the storage of a kernel with many idle channels small, and returning the table with the last call needs no reclamation pass. The pair lock already orders a reply against a close, so using it for the deadline and the cancellation as well makes the four endings exclusive without another lock; the space's own gate is a leaf that guards only the free chain and the heap. One heap entry per table, not per call, bounds the heap by the pool and lets the per-end deadline order stay in the table. `CallSpaceBenchmarkTests` holds begin with reply, with cancellation and with expiry equal at 16 and 16,384 other ends with calls outstanding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2538, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
