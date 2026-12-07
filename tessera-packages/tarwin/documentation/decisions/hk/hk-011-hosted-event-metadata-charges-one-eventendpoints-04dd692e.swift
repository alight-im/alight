import DocKit

/// DocKit conversion of `HK-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-011 — Hosted event metadata charges one EventEndpoints allocation stride separately from event object headers.", path: "tarwin/decisions/hk/hk-011-hosted-event-metadata-charges-one-eventendpoints-04dd692e")
enum DecisionHK011HostedEventMetadataChargesOneEventendpoints04DD692E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted event metadata charges one `EventEndpoints` allocation stride separately from event object headers. Standalone events use the sole live handle family of their endpoint; paired events use the union of live endpoint families. Cross-process sharing, no live family, or an endpoint grant queued in IPC makes the record external, while dead endpoints contribute no owner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint but does not separate event endpoint records from object headers. The endpoint record is fixed kernel state that coordinates signaling and endpoint destruction, so it follows the same movable-object ownership rule as port and channel-pair state. Union ownership is required for a pair because either surviving endpoint can keep the record meaningful; for the currently published standalone event surface this reduces exactly to sole-handle-family ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 994, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
