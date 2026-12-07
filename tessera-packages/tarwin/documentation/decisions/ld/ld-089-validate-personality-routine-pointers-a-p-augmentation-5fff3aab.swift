import DocKit

/// DocKit conversion of `LD-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-089 — Validate personality-routine pointers: a P augmentation personality pointer decoded…", path: "tarwin/decisions/ld/ld-089-validate-personality-routine-pointers-a-p-augmentation-5fff3aab")
enum DecisionLD089ValidatePersonalityRoutinePointersAP5FFF3AAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate personality-routine pointers: a `P` augmentation personality pointer decoded with an absolute or pc-relative, non-indirect encoding must lie inside an executable PT_LOAD memory extent of the image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The personality routine is code the unwinder calls for every frame of the CIE's functions (TVISA §14.4); a pointer outside executable memory cannot name it, so no unwind through those frames could proceed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1092, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
