import DocKit

/// DocKit conversion of `NET-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-016 — Endpoint readiness rendering is event-invalidated rather than a per-pass endpoint-table scan.", path: "tarwin/decisions/net/net-016-endpoint-readiness-rendering-is-event-invalidated-rather-547bce35")
enum DecisionNET016EndpointReadinessRenderingIsEventInvalidated547BCE35 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint readiness rendering is event-invalidated rather than a per-pass endpoint-table scan. NetPump records typed invalidations at connection, listener, session, datagram-mailbox and raw-mailbox mutation points; NetWorker reverse-indexes transport ids to endpoint koids, additionally dirties endpoints for operation polling and explicit mutations, drains TCP transition evidence every pass, and recomputes only dirty endpoints after loopback has settled. Installing a signal sink renders all live endpoints once. Read shutdown is local end-of-stream and therefore raises READABLE even without peer input.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15 readiness must reflect live endpoint state, while Tarwin §21 and the workspace performance rule forbid quiet passes whose cost grows with unrelated endpoints. The mutation point is the only place that knows which transport object changed; typed events preserve that knowledge across pump/worker ownership. Reverse indexes keep input on joined MPTCP subflows and listener promotions independent of endpoint count, operation-endpoint invalidation bounds extra work by work already performed, and the one-time sink installation scan establishes a correct baseline without becoming hot-loop cost. Because read shutdown makes every present and future read complete locally, it is end-of-stream for readiness even though TCP carries no read-shutdown wire signal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 582, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
