import DocKit

/// DocKit conversion of `DV-165` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-165 — Hot-unplug commitment is exact across the asynchronous section 8.7 removal script.…", path: "tarwin/decisions/dv/dv-165-hot-unplug-commitment-is-exact-across-the-asynchronous-e8b63c5f")
enum DecisionDV165HotUnplugCommitmentIsExactAcrossE8B63C5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hot-unplug commitment is exact across the asynchronous section 8.7 removal script. `nodeRemovalBegan` commits each scripted node before the first prepare or stop driver call: the visible lifecycle still reaches Removed only after the script, but in-flight probe, start, power and restart answers become inert, any armed replacement timer is retired so its queued fire is stale, and a crash or hang orders only the idempotent kill rather than consuming the restart budget or launching a replacement for a device that is leaving. `DeviceKitHardwareRemovalCoordinator` composes that commitment with `HardwareRemovalBatchExecution`: it commits every scripted node before minting work, keeps independent subtrees concurrent and each subtree serialized, and at the batch-wide barrier retires every node from `DeviceKitManagerRuntime` exactly once in deterministic leaf-to-root order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A device that is physically leaving cannot remain eligible for new probe, start, power or restart work merely because its removal script is asynchronous; those answers belong to the old machine generation. At the same time the visible lifecycle cannot jump to Removed before the required driver calls. Committing supervision at the start while serializing the scripted calls separates machine membership from lifecycle visibility without consuming restart budget for a removal the system already owns. Tests: `DeviceKitRemovalCommitment` behavior across in-flight answers, timers, crashes, subtree ordering and exactly-once retirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 48, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
