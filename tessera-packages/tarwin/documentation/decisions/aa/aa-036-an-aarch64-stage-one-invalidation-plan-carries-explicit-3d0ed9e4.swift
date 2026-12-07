import DocKit

/// DocKit conversion of `AA-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-036 — An aarch64 stage-one invalidation plan carries explicit machine-wide FEAT_TLBIRANGE…", path: "tarwin/decisions/aa/aa-036-an-aarch64-stage-one-invalidation-plan-carries-explicit-3d0ed9e4")
enum DecisionAA036AnAarch64StageOneInvalidationPlan3D0ED9E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An aarch64 stage-one invalidation plan carries explicit machine-wide FEAT_TLBIRANGE availability and exposes construction directly from `ArmOptionalProcessorFeatures`. When the feature intersection is absent the same bounded iterator emits one mandatory single-page inner-shareable broadcast per exact 16 KiB page; when present it keeps the existing largest exact range decomposition. Neither mode rounds outside the requested interval or allocates storage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires broadcast invalidation on aarch64, while FEAT_TLBIRANGE is only a §5.1 optional feature. A range-only iterator would be correct on some machines and architecturally undefined on others; duplicating fallback decomposition in memory-management composition would invite divergent rounding. Making feature availability plan state keeps the optional instruction an optimization and the single-page broadcast the correctness baseline.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1503, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
