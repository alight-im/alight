import DocKit

/// DocKit conversion of `DV-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-003 — The DeviceKit manager registry keeps stable 128-bit IDs immutable, rejects duplicate…", path: "tarwin/decisions/dv/dv-003-the-devicekit-manager-registry-keeps-stable-128-bit-83054f92")
enum DecisionDV003TheDevicekitManagerRegistryKeepsStable83054F92 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The DeviceKit manager registry keeps stable 128-bit IDs immutable, rejects duplicate stable IDs and dangling power dependencies, publishes client-visible properties only through family publication policy, and reports watcher overflow as an explicit lap followed by a rebuilt matching baseline. Lifecycle transitions are the exact DeviceKit §8.3 edges; property, family and power mutations are visible only as change notifications on already matched nodes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §5 defines registry semantics but not duplicate-ID handling, watcher overflow recovery, or whether implementation-internal properties are queryable; §8.3 gives states without a complete transition table. Treating the diagrammed lifecycle paths as exhaustive preserves recovery transitions without inventing shortcuts, while explicit lapping and baseline rebuild are the narrow lossless-resumption semantics for a finite watch queue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1069, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
