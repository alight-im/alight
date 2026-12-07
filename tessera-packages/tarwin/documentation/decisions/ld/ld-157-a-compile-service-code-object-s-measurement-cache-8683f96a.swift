import DocKit

/// DocKit conversion of `LD-157` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-157 — A compile-service Code object's measurement cache is SealedCodeIndex in tarwin-loader…", path: "tarwin/decisions/ld/ld-157-a-compile-service-code-object-s-measurement-cache-8683f96a")
enum DecisionLD157ACompileServiceCodeObjectS8683F96A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A compile-service Code object's measurement cache is `SealedCodeIndex` in `tarwin-loader`: at seal measurement time the memory manager copies every frozen 1 KiB chunk once through caller-pinned scratch, builds every BLAKE3 tree level including promoted rightmost nodes in caller-pinned CV storage, and binds the resulting root as the object digest. At a page fault the index emits exactly the sibling CVs of that page's chunks in `verifyFilePage` order; `sealedCodeFramePageIn` hashes the private frame itself and only then lets `SealedCodeObject.pageIn` publish or invalidate. The object is measured as its whole page-aligned byte count, so there is no unsigned tail inside a page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.4 and 25.3 require compile-service code pages to be verified against the sealed BLAKE3 tree on every page-in, but do not state where the tree over a memory object comes from. Recomputing it on a fault would scan the object, while trusting a digest or proof supplied by the compile service would violate the kernel-measurement boundary. Pinned complete tree storage costs linear memory once and makes page-in cost one page plus logarithmic witnesses; the memory manager owns chunk reads because object frames need not be contiguous. Tests `SealedCodeIndexTests` cover the published BLAKE3 vector, odd-leaf promotion, wrong-position and tampered frames, read failure, insufficient witness space and overlap refusal; benchmark `SealedCodeIndexBenchmarkTests.testWitnessGenerationDoesNotScanTheObject`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 258, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
