import DocKit

/// DocKit conversion of `DV-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-031 — DeviceKit manager logging is a typed structured-event boundary, not formatted text inside decision logic.", path: "tarwin/decisions/dv/dv-031-devicekit-manager-logging-is-a-typed-structured-event-e8cd3ed2")
enum DecisionDV031DevicekitManagerLoggingIsATypedE8CD3ED2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit manager logging is a typed structured-event boundary, not formatted text inside decision logic. The registry emits a lifecycle event only after a committed legal transition (initial appearance counts as entry into Discovered, and subtree deletion emits the final transition to Removed). The node supervisor emits match/start/restart records tagged with exact node and stable IDs; probe-decline reasons are truncated to 256 bytes of text before buffering, completed restarts use the monotonic interval from failure to Running plus the candidate-local restart ordinal, and pending supervisor records are bounded at 64 with an explicit overflow bit. The manager shell must drain that buffer with the actions of every supervisor call; Ember logging owns timestamps, transport, persistence, log-list filtering and crash-report delivery.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §21 mandates categories and which events must be logged but does not define event representation, the boundary between decision logic and the log transport, or protection against unbounded driver-supplied text. Typed events preserve the exact diagnostic facts without inventing strings in the core; bounded pending storage is required because the manager cannot let one repeatedly failing driver consume memory before the transport drains its records.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1139, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
