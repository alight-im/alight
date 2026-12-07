import DocKit

/// DocKit conversion of `BO-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-147 — Processor publication is bound not only to consumption of the composition's one…", path: "tarwin/decisions/bo/bo-147-processor-publication-is-bound-not-only-to-consumption-e0973d35")
enum DecisionBO147ProcessorPublicationIsBoundNotOnlyE0973D35 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Processor publication is bound not only to consumption of the composition's one secondary-startup drive, but to the exact controller evidence that drive consumed. The composition records the driven controller's immutable inventory extent, mutable startup-state extent and internal drive proof before the first machine-visible doorbell; publication of a multiprocessor population requires the presented controller's extents and proof to be exactly that consumed evidence. A post-drive value copy sharing that backing evidence and proof is accepted, while a replacement controller — even over equal firmware identities or reconstructed over the same memory — is exact pre-write `secondaryStartupControllerEvidenceMismatch` evidence naming which extent or proof still matches. The check follows the immutable-artifact, inventory, state and publication-overlap proofs, changes no machine or ordering state and consumes nothing; boot-processor-only publication still needs no drive, and a failed drive's incomplete original states remain the controller's own more exact refusal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-145 closed the raw outside-drive hole with a consumption bit, but a caller could still drive one controller and present a replacement: equal firmware identities passed inventory comparison while caller-written terminal states in replacement scratch satisfied the controller's own all-or-nothing proof, even though none of those transitions were driven inside the composition's mechanism, trampoline and entry-point proofs. Binding publication to the consumed controller evidence is the only way to make the startup authority and the publication authority the same machine transition without serializing publication into the drive itself. Tests: `EarlyBootCompositionTests` replacement-controller, shared-evidence value-copy and exact-refusal cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 35, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
