import DocKit

/// DocKit conversion of `DV-163` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-163 — HardwareRemovalBatchExecution supplies the interleaving policy for one reconciliation batch.", path: "tarwin/decisions/dv/dv-163-hardwareremovalbatchexecution-supplies-the-interleaving-d4b3c3e4")
enum DecisionDV163HardwareremovalbatchexecutionSuppliesTheInterleavingD4B3C3E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HardwareRemovalBatchExecution` supplies the interleaving policy for one reconciliation batch. Independent provider-plane subtrees start together in deterministic plan order because §8.7 orders no edge between them, while each subtree keeps `HardwareRemovalExecution`'s one-call serialization. A batch whose root or node ownership overlaps is rejected. The batch mints one nonzero generation space across every subtree, indexes completion and retry by token and root rather than rescanning unrelated removals, maintains the unfinished-subtree count incrementally, makes late answers to lost transport attempts stale across the whole batch and treats foreign answers as inert. Driver-visible failures are recorded in answer order with exact root, step and bounded error without vetoing their own mandatory sequence or an independent peer. `.finished` is the batch-wide barrier before registry mutation and additions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DV-162 deliberately left interleaving across independent removals to the manager shell, but reconciling one revision can produce several independent removal plans. Starting them strictly one at a time would invent cross-subtree ordering and delay independent hardware unnecessarily, while issuing them without a batch owner would make answer namespaces and completion barriers shell accidents. One generation space preserves exact retry/staleness ownership without serializing independent hardware behind one tree's driver. Tests: `DeviceKitAuthorityPackageRemoval` batch ordering, overlap refusal, stale/foreign answers, exact failure attribution and completion-barrier cases; benchmark: completion flat beside 2,048 unrelated live removal subtrees.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 60, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
