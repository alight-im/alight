import DocKit

/// DocKit conversion of `NET-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-110 — A multipath subflow's bound mappings are MpMappingSlab: records over memory fixed at…", path: "tarwin/decisions/net/net-110-a-multipath-subflow-s-bound-mappings-are-mpmappingslab-70c59c3e")
enum DecisionNET110AMultipathSubflowSBoundMappings70C59C3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A multipath subflow's bound mappings are `MpMappingSlab`: records over memory fixed at connection creation, sized at the layout's 128 `mappingRecords` — one per first-transmission flight record. Acknowledgments free mappings with the flights they rode, first transmissions probe the ring before committing sequence space, and a full ring is the same transport backpressure as a full flight ring; a session scheduler that cannot assign a chunk holds it. The subflow's reports for its session are `MpSubflowEventSlab`, also fixed at creation at the layout's `mpEventCapacity` and sized to several undrained input passes. Composition drains after every pass, so a full event ring means the session has stopped reading a subflow it must treat as failed, and the refused fact is dropped. `TcpConnectionLayout` carries the `mappingWords` and `eventWords` sections in the same NET-104 shape, and the growing `MpMappingQueue`/`MpSubflowEventQueue` wrappers no longer reach the connection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Multipath TCP state is part of section 21's reliable stream, but growing mapping and event queues would be allocation points in the kernel profile. Fixed slabs make connection memory exact without hidden allocation, probing before first-transmission publication preserves sequence-space atomicity, and treating exhausted owner-supplied rings as backpressure or a stopped session preserves exact failure behavior rather than dropping facts silently. Tests: `MpScheduler` and `TcpConnectionLayout` multipath slab cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 236, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
