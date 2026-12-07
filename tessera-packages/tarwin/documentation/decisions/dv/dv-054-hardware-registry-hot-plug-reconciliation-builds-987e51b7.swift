import DocKit

/// DocKit conversion of `DV-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-054 — Hardware-registry hot-plug reconciliation builds transaction-local exact indexes before…", path: "tarwin/decisions/dv/dv-054-hardware-registry-hot-plug-reconciliation-builds-987e51b7")
enum DecisionDV054HardwareRegistryHotPlugReconciliationBuilds987E51B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hardware-registry hot-plug reconciliation builds transaction-local exact indexes before comparing or propagating anything: snapshot membership is keyed by the already validated unique device location, current-node membership by location, provider adjacency by parent node identifier, and IOMMU-alias adjacency by group. Complete `HardwareDevice` equality remains the preservation test; the location key is never a substitute for equality. A group's membership edge list is expanded at most once in a transaction even when many members join or are otherwise invalidated. Commit captures the surviving group set once before teardown. The canonical registry remains the parent-first node array, and the indexes are discarded with the transaction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.1 requires hot-plug, removal and surprise-removal changes through the device registry but does not define reconciliation complexity. Reconciliation runs under the lock that gates slot operations, so the repository's performance rule requires cost proportional to the snapshot plus affected edges rather than a full-registry scan per device or repeated membership scans per group member. Keeping indexes transaction-local preserves the exact persistent representation while making the whole-chain replacement benchmark at the 4,096-device registry bound scale linearly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1162, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
