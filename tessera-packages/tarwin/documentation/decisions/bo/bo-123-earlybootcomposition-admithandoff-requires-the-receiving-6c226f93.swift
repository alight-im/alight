import DocKit

/// DocKit conversion of `BO-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-123 — EarlyBootComposition.admitHandoff requires the receiving kernel's approved train window…", path: "tarwin/decisions/bo/bo-123-earlybootcomposition-admithandoff-requires-the-receiving-6c226f93")
enum DecisionBO123EarlybootcompositionAdmithandoffRequiresTheReceiving6C226F93 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition.admitHandoff` requires the receiving kernel's approved train window as part of admission rather than treating train acceptance as an optional proof outside the composition. The immutable producer train must appear in the caller's ordered history ending at the receiving train before the handoff artifact can exist; a producer outside that window is the unchanged `producerTrainOutsideWindow` handoff evidence inside `handoffAdmission`, and no ordering or composition state changes. The window remains caller-pinned immutable kernel-image evidence rather than calendar inference, because approval is a release-policy fact of the receiving image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 and section 33 make train-window acceptance part of whether a boot-information producer may be trusted by the receiving kernel. A machine-reaching composition that admitted deep ownership evidence without that proof could enter a producer the receiving image never approved. Keeping the window inside the one admission transition closes the composition gap without inventing time-based policy. Tests: `EarlyBootCompositionTests.aProducerOutsideTheApprovedTrainWindowCannotEnterTheComposition` and the composition admission cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 180, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
