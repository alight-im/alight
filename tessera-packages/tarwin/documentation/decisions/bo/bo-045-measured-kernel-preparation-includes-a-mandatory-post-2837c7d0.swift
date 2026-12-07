import DocKit

/// DocKit conversion of `BO-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-045 — Measured-kernel preparation includes a mandatory post-admission anti-rollback…", path: "tarwin/decisions/bo/bo-045-measured-kernel-preparation-includes-a-mandatory-post-2837c7d0")
enum DecisionBO045MeasuredKernelPreparationIncludesAMandatory2837C7D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Measured-kernel preparation includes a mandatory post-admission anti-rollback composition point before measurement. The platform must discharge the previous confirmed boot's floor transition there, prove that it is not yet due, or boot recovery without a normal-slot transition; persistence uncertainty and transport failure refuse the boot before PCR/DICE side effects. Raw-SoC preparation passes through the same boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.5 makes confirmed-boot floor advancement part of tarboot rather than init, while the authentication and measurement primitives alone left its ordering to caller discipline. A required hook keeps the transition architecture- and counter-transport-independent (TPM NV or secure element) without letting a boot composition silently omit it; performing it only after whole-archive, slot, rollback and native-image admission prevents unauthenticated bytes from moving the floor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 296, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
