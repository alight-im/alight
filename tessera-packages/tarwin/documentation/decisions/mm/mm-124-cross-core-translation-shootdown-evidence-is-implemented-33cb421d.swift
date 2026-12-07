import DocKit

/// DocKit conversion of `MM-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-124 — Cross-core translation-shootdown evidence is implemented in tarwin-mm itself rather…", path: "tarwin/decisions/mm/mm-124-cross-core-translation-shootdown-evidence-is-implemented-33cb421d")
enum DecisionMM124CrossCoreTranslationShootdownEvidenceIs33CB421D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cross-core translation-shootdown evidence is implemented in `tarwin-mm` itself rather than by making the layer-1 memory package depend on layer-2 `tarwin-sync`. The memory-local coordinator uses the same serialized monotonic-ticket mailbox contract as MM-112; architecture code supplies broadcast/local invalidation, IPI delivery and CPU-residency evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §36.1 forbids a lower package from depending on a higher layer, while §§13 and 18.3 make backing and ASID reuse depend on completed translation invalidation. Keeping the evidence primitive at the memory boundary preserves the package layering without weakening completion ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1055, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
