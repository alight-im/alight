import DocKit

/// DocKit conversion of `FZ-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-038 — The image-paging target uses the BLAKE3 reference input and published test-vector roots…", path: "tarwin/decisions/fz/fz-038-the-image-paging-target-uses-the-blake3-reference-e57f866c")
enum DecisionFZ038TheImagePagingTargetUsesTheE57F866C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `image-paging` target uses the BLAKE3 reference input and published test-vector roots for lengths 4097, 8192 and 16384, then treats proof feeding as a state-machine input rather than a byte format: page size, offset and root choice, then operations that offer exact, wrong-chunk, corrupted-content, missing-sibling, reordered-sibling, surplus-sibling, forged-tree, bad-length and incomplete-leaf proofs; the sealed-code side plays the same plans into `sealedCodePageIn`, including out-of-range pages and attempts after invalidation. The oracle computes the valid geometry and the exact next-chunk state machine itself. A requested defect that does not alter the proof actually offered (reordering zero or one sibling, or dropping a nonexistent sibling) is sound rather than falsely negative.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 rule 2 requires every code page to verify against the build identifier at page-in and section 34.1 names tampered pages after load, but neither defines a malformed-input encoding for a streaming inclusion proof. Normalizing input into meaningful proof defects reaches tree-order and lifecycle mistakes random bytes almost never construct. Exact comparison is appropriate because a wrong acceptance publishes unsigned code while a wrong refusal is availability damage; the public BLAKE3 vectors keep the oracle independent of the implementation's own root calculation. Tests `ImagePagingFuzzTests`; target `tarwin-fuzz --target image-paging`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2762, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
