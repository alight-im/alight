import DocKit

/// DocKit conversion of `HK-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-010 — Hosted port metadata charges the fixed PortObject allocation and its complete 256-entry…", path: "tarwin/decisions/hk/hk-010-hosted-port-metadata-charges-the-fixed-portobject-852a2180")
enum DecisionHK010HostedPortMetadataChargesTheFixed852A2180 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted port metadata charges the fixed `PortObject` allocation and its complete 256-entry `PortSlot` slab to the sole live process family able to reach the port handle. Cross-process sharing, no live process family, or a port grant queued in IPC makes the storage external. User completion-ring bytes are excluded because they are address-space memory rather than kernel object payload.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint but does not enumerate port payload state. A port is a singular movable object, so the HK-006 sole-live-handle-family rule is the natural owner for its fixed kernel state; unlike channel pair state there is no second endpoint whose family must be unioned. The slab is preallocated at creation and remains resident whether or not operations occupy it, while ring bytes already belong to user memory accounting and must not be double-charged as kernel metadata.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 993, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
