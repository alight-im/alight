import DocKit

/// DocKit conversion of `PW-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-024 — CPU energy models are exact per-frequency operating-point tables validated in caller-pinned fixed storage.", path: "tarwin/decisions/pw/pw-024-cpu-energy-models-are-exact-per-frequency-operating-857bd3e4")
enum DecisionPW024CpuEnergyModelsAreExactPer857BD3E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        CPU energy models are exact per-frequency operating-point tables validated in caller-pinned fixed storage. The retained accounting table stores only frequency and measured microwatts rather than the scheduler's normalized placement cost or transient firmware decode fields. Each CPU names a half-open range, ranges may exactly overlap to share identical certified cluster tables, lookup is direct to the CPU plus binary search inside its static range, and a frequency absent from the certified table is unmodelled rather than interpolated or charged at a neighboring rate. Boot composition may normalize disjoint or exactly shared unordered firmware slices with an in-place fixed-storage heap sort before validation; partially overlapping slices are valid only when already consistently ordered because independent normalization would be ambiguous.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.5 requires CPU energy from the energy model and runtime per frequency but does not specify the model representation or how to treat frequencies outside it. Exact certified operating points avoid fabricating measurements; retaining only the accounting projection avoids pinning every firmware-performance field merely to answer joules, sharing immutable ranges avoids per-CPU table duplication, and binary search keeps frequency-change accounting independent of unrelated CPUs and accounting history without requiring firmware tables to be dense or sorted in their wire order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1808, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
