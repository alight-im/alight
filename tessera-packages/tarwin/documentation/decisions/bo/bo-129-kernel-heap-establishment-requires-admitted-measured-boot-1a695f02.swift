import DocKit

/// DocKit conversion of `BO-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-129 — Kernel heap establishment requires admitted measured-boot evidence.", path: "tarwin/decisions/bo/bo-129-kernel-heap-establishment-requires-admitted-measured-boot-1a695f02")
enum DecisionBO129KernelHeapEstablishmentRequiresAdmittedMeasured1A695F02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel heap establishment requires admitted measured-boot evidence. After boot-entropy admission and the exact-once seed handout, `EarlyBootComposition.establishHeap` refuses with exact `measuredBootNotAdmitted` evidence before the IM-044 ordering transition whenever no verified measured-boot artifact exists; admission itself remains a one-shot machine-reading operation outside the phase ordering, and the refusal leaves machine and ordering state unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 makes boot-set and boot-configuration measurements evidence of the machine that booted, so an optional verification API does not authorise a heap on a machine whose handed log was never proven against live PCRs 8 and 9. Gating the terminal heap transition closes that hole without making measurement admission a hidden ordering phase. Tests: `EarlyBootCompositionTests`, `MeasuredBootVerificationTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 140, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
