import DocKit

/// DocKit conversion of `HK-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-023 — Hosted endpoint worker records charge each live endpoint binding's exact worker record…", path: "tarwin/decisions/hk/hk-023-hosted-endpoint-worker-records-charge-each-live-endpoint-697f46cd")
enum DecisionHK023HostedEndpointWorkerRecordsChargeEach697F46CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted endpoint worker records charge each live endpoint binding's exact worker record bytes — the binding-table entry, its creation metadata, and any read-shut or linger edge-state membership — to the sole live handle family of the movable endpoint object, with sharing or IPC transit external. Occupancy lasts from endpointCreate until object destruction removes the binding regardless of bind, connect or shutdown state. Pump-side protocol state (connections, listeners, mailboxes and traffic-driven buffers) is dynamic memory outside this fixed-record audit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint, and the binding record exists because a live process created the endpoint and is released exactly when the object dies. The endpoint is one movable kernel object rather than a pair, so the record follows the same live-handle-family rule as timers and ports; charging the interface worker or first binder would be creator-owner accounting. The pump boundary is honest non-action: connection and buffer sizes depend on traffic and protocol drain outlives the object, so they belong to a future dynamic-memory accounting pass rather than the fixed-table sweep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1006, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
