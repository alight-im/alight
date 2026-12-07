import DocKit

/// DocKit conversion of `BO-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-145 — Processor publication of a population with secondary processors requires the…", path: "tarwin/decisions/bo/bo-145-processor-publication-of-a-population-with-secondary-92cce1e5")
enum DecisionBO145ProcessorPublicationOfAPopulationWith92CCE1E5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Processor publication of a population with secondary processors requires the composition's own secondary-startup drive. `publishProcessorPopulation` refuses with exact pre-write `secondaryStartupNotDriven` evidence when the drive attempt was never consumed, after the corruption and substitution proofs and before any publication write. Consumption rather than completion is the artifact: a consumed drive whose secondaries never entered reaches the controller's own all-or-nothing refusal, while a boot-processor-only machine has no secondaries to drive and publishes without it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-140 and BO-141 closed transport-specific issue-closure substitution, but the controller's all-or-nothing state still proved only what its scratch recorded, not how those transitions were driven. A raw drive outside the composition could write kernel-entered states without the composition's mechanism, trampoline or entry-point proofs. The check is pre-write and consumes nothing, so the caller can still drive the one startup attempt and publish afterwards. Tests: `EarlyBootCompositionTests` missing-drive, consumed-failure and transport-surface publication cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 47, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
