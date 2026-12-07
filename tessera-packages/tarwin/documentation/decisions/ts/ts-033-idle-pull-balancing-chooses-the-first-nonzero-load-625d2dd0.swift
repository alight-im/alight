import DocKit

/// DocKit conversion of `TS-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-033 — Idle-pull balancing chooses the first nonzero-load donor in cluster-then-system order…", path: "tarwin/decisions/ts/ts-033-idle-pull-balancing-chooses-the-first-nonzero-load-625d2dd0")
enum DecisionTS033IdlePullBalancingChoosesTheFirst625D2DD0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle-pull balancing chooses the first nonzero-load donor in cluster-then-system order and transfers one dispatcher-selected ready thread through the same exact snapshot discipline as wake migration. The idle destination must pass hard placement and import/ledger preflight before machine-frame ownership or queue state changes; the frame move precedes export, and failure before export leaves every queue and ledger unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires cluster-then-system pulls but does not define empty-cluster fallback or the transaction order. A zero-load CPU has no work to pull, while preflight-before-mutation preserves the exact migration invariant of TS-018 without inventing batch scanning semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 674, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
