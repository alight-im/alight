import DocKit

/// DocKit conversion of `IP-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-051 — A thread blocked on a port lends its class to work that will complete on that port…", path: "tarwin/decisions/ip/ip-051-a-thread-blocked-on-a-port-lends-its-c21c2601")
enum DecisionIP051AThreadBlockedOnAPortC21C2601 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A thread blocked on a port lends its class to work that will complete on that port through the scheduler's `WaitPropagation` graph (`.portCompletion`). `PortCompletionWaits` records an asynchronous operation from the moment a known thread works on it (a server thread dequeued an asynchronous `Channel.call` request in `Service.receive`) until its completion is posted, cancelled or failed or that thread exits, and a thread from the moment it blocks in `Port.wait` or `Port.enter` until it stops waiting. The graph gives a waiter one edge, so each blocked thread is paired with exactly one recorded operation of its port: one nobody lends to, or else the oldest; when a lender leaves or an operation gains a worker, a lender moves over from an operation that has two or more, so no operation is unraised beside a doubly served one. With no recorded operation a blocked thread lends nothing and is paired as soon as one appears. A `Deadline` waiter lends `UserInteractive`; a thread paired with an operation it is itself working on lends nothing. This refines IP-050: an asynchronous call still lends nothing by itself, only through a thread waiting on its port.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 rule 3 lists a port completion a thread is waiting for among the waits that raise the work to the waiter's class, and section 16.3 makes a port's waiters a work pool woken one per completion. A port wait names no single operation, and the propagation graph is one edge per waiter because every other wait has one owner; pairing one waiter with one operation matches the one-per-completion wake rule, raises every operation when the pool is at least as large as the outstanding work, and lets two waiters share an operation (never leaving a high-class waiter unpaired) when it is not. Work with no thread yet (a request still queued) has nothing to raise, as in IP-050. Each table operation costs only the pairings that change, through hash indexes over fixed slots, so it can sit on the port sleep and wake paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1781, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
