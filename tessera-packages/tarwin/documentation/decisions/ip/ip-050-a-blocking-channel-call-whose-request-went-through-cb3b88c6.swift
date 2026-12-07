import DocKit

/// DocKit conversion of `IP-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-050 — A blocking Channel.call whose request went through the channel queue (no receiver…", path: "tarwin/decisions/ip/ip-050-a-blocking-channel-call-whose-request-went-through-cb3b88c6")
enum DecisionIP050ABlockingChannelCallWhoseRequestCB3B88C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A blocking `Channel.call` whose request went through the channel queue (no receiver parked on the caller's CPU, or a message too large for the register path) lends its class through the scheduler's `WaitPropagation` graph, not through a donated scheduling context. `QueuedServiceWaits` records the blocked caller by (Service, transaction) when the request is queued; the `.ipc` edge from caller to server begins when a server thread dequeues the request in `Service.receive` and ends when the caller's wait ends (matched reply, deadline, cancellation, peer close) or the server thread exits. A `Deadline` caller lends `UserInteractive`, and a `Deadline` thread in the chain passes on what it receives. An asynchronous call lends nothing. A server thread that exits detaches from its calls without ending them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 rule 3 requires a thread waiting on work done by another through IPC to raise that work to its own class until the wait ends, and section 12.5 donates the whole context only for the direct switch of section 16.4. A queued request has no thread working on it until one receives it, so that is where the wait gains an owner. Budget and period cannot be lent to a thread that runs in its own scheduling slot on possibly another CPU, so a deadline caller lends the highest QoS class, which is all the graph carries. The request of an exited server thread is still answerable by another thread of the service, by the deadline or by channel close, so ending the call there would fail a caller the spec does not fail.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1780, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
