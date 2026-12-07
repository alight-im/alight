import DocKit

/// DocKit conversion of `LD-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-038 — Carry exact CPU-target refusal causes in admission results: a required feature absent…", path: "tarwin/decisions/ld/ld-038-carry-exact-cpu-target-refusal-causes-in-admission-e94f6d81")
enum DecisionLD038CarryExactCpuTargetRefusalCausesE94F6D81 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry exact CPU-target refusal causes in admission results: a required feature absent from independently trusted CPU evidence produces the `TVISA-RT-0004` unsupported-feature cause, and a fixed-width image whose nonzero vscale differs from the process scale produces the `TVISA-RT-0002` incompatible-process-scale cause. Malformed target notes or malformed trusted evidence remain generic invalid results because those runtime causes belong to otherwise conforming image admission. The Boolean target-feature and svec wrappers are preserved for structural composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires the loader to check CPU features with `TVISA-RT-0004` and the svec mode with `TVISA-RT-0002`. Boolean target admission loses those mandated causes or forces callers to reconstruct them after the fact; carrying them at the comparison boundary keeps malformed evidence distinct from the exact runtime refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1018, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
