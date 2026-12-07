import DocKit

/// DocKit conversion of `MM-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-056 — Conformance pins for the memory/arch primitive surface live in the TarwinConformance…", path: "tarwin/decisions/mm/mm-056-conformance-pins-for-the-memory-arch-primitive-surface-7300ca46")
enum DecisionMM056ConformancePinsForTheMemoryArch7300CA46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Conformance pins for the memory/arch primitive surface live in the TarwinConformance package as a MemoryConformanceTests target depending on the three arch packages and tarwin-mm, pinning spec-exact encodings (MAIR/PAT/PBMT, TLBI/INVLPG/INVPCID/SFENCE operands, stage-2 and VT-d forms) and cross-cutting invariants (WB zero encoding, encoding-exact match predicates, generation-driven selective invalidation, misaligned read-back rejection) independent of package unit tests.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Unit tests prove implementation behavior inside each package; the conformance layer proves the spec-visible contract across packages, so an encoding drift or a weakened invariant fails against pinned hardware values rather than against the implementation's own expectations. Two initial pins were wrong where the implementation was right, which is exactly the independent-checking value the layer exists for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 647, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
