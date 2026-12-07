import DocKit

/// DocKit conversion of `MM-233` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-233 — Compressed-memory aging collects processor access evidence before it halves resident frame ages.", path: "tarwin/decisions/mm/mm-233-compressed-memory-aging-collects-processor-access-evidence-5f73baed")
enum DecisionMM233CompressedMemoryAgingCollectsProcessorAccess5F73BAED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compressed-memory aging collects processor access evidence before it halves resident frame ages. `TranslationFormat` exposes the architecture's leaf access evidence (x64 and rv64 accessed, aarch64 access flag) and the exact bit-clearing transformation; `UserPageTable.clearAccessedLeaves` walks only the user half, clears every set leaf in place, reports its physical extent and completes one user-range invalidation before returning, and `UserTranslations.collectAccessedFrames` resolves every accessed virtual page through its mapping into `MemoryObjectSpace.noteAccess`. `KernelMemorySpace.collectMemoryAccesses` composes that scan over every live address space under the memory lock; the pressure thread's host collects it immediately before `MemoryComposition.ageMemoryColdness`, and a refusal skips the epoch rather than aging blind. All base pages of an accessed large translation are touched because the architecture's evidence does not say which part was used; the virtual mapping, not the physical address, decides the object page, so file leases and backing outside the object pool cannot be mistaken for an anonymous frame at the same physical offset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires reclamation to select cold pages, but after a fault publishes a translation ordinary user accesses are satisfied entirely by the processor's page-table walk and never re-enter the memory manager. Without collecting hardware access evidence the aging counter would treat a hot page exactly as a cold one and compression would violate the coldness order. The bit is already architectural evidence; scanning and clearing it at the aging epoch is the only mechanism that sees those accesses without interposing on every load and store. In-place update followed by invalidation is the architecture packages' own live-edit classification for an access-bit-only change. Touching every page of a large translation is conservative and exact about what the evidence can prove. Tests `userPageTableCollectsAndClearsHardwareAccessEvidence`, `accessAgingSeesUsesSatisfiedByHardwareWalkedTranslations` and `TranslationTests.testAccessAgingUsesHardwareEvidenceInPublishedTables`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2851, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
