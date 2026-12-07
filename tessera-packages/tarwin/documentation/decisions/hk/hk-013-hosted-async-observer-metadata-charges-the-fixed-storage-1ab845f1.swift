import DocKit

/// DocKit conversion of `HK-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-013 — Hosted async-observer metadata charges the fixed storage assigned to a live observed…", path: "tarwin/decisions/hk/hk-013-hosted-async-observer-metadata-charges-the-fixed-storage-1ab845f1")
enum DecisionHK013HostedAsyncObserverMetadataChargesThe1AB845F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted async-observer metadata charges the fixed storage assigned to a live observed object — one `SignalRegistry.Entry`, one initialized `SignalObservers` record, and that object's complete eight-slot `ObserverSlot` FIFO — to the sole live process family able to reach the observed object handle. Cross-process sharing, IPC transit, or no live family makes it external. Destination ports do not own this storage; their fixed port slabs are already charged separately. Unassigned global observer capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint but does not classify observer-list state. The observer slab is part of the observed object's kernel payload because final source-object destruction withdraws every waiter and releases the entry regardless of which processes own destination ports. A cross-process waiter can affect when an entry becomes empty, but it cannot keep the source object or its observer storage alive; therefore movable-source-object family ownership is the narrowest honest rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 996, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
