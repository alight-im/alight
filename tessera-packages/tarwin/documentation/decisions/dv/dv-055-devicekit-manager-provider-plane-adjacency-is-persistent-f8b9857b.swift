import DocKit

/// DocKit conversion of `DV-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-055 — DeviceKit manager provider-plane adjacency is persistent indexed state committed with…", path: "tarwin/decisions/dv/dv-055-devicekit-manager-provider-plane-adjacency-is-persistent-f8b9857b")
enum DecisionDV055DevicekitManagerProviderPlaneAdjacencyIsF8B9857B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit manager provider-plane adjacency is persistent indexed state committed with node insertion and removal, not a temporary map rebuilt by scanning the registry for every removal. The node record remains authoritative for provider identity; the adjacency index is only a redundant exact representation of those immutable edges. Removal ordering still sorts only the subtree's sibling sets, making hot-unplug cost proportional to the affected subtree rather than unrelated devices.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.7 requires leaf-first provider-plane removal but does not define how removal order is computed. Because hot-plug removal is a latency-visible manager operation and the repository forbids costs that grow with unrelated registry population, the registry must maintain the same adjacency incrementally it would otherwise reconstruct. Keeping node records authoritative preserves one canonical representation while the redundant index is checked and maintained in the same mutation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1163, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
