import DocKit

/// DocKit conversion of `SE-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-102 — The build identifier's BLAKE3 tree verification lives in allocation-free fixed storage…", path: "tarwin/decisions/se/se-102-the-build-identifier-s-blake3-tree-verification-lives-2291ab3b")
enum DecisionSE102TheBuildIdentifierSBlake3Tree2291AB3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The build identifier's BLAKE3 tree verification lives in allocation-free fixed storage in `tarwin-security/Sources/TarwinSecurity`. `Blake3Stream` computes the whole-image BLAKE3-256 root in arrival order with one delayed 1,024-byte chunk and a 54-entry right-to-left chaining-value frontier, never sealing a filled chunk until another byte proves it is not final; a finished or failed stream never produces a second digest. The loader's per-chunk proof is the canonical bottom-up sequence of sibling subtree chaining values, with positions derived from the chunk count and each split giving the left subtree the largest power-of-two chunk count strictly below its parent's. `blake3VerifyChunk` recomputes the path, refuses malformed depth, chunk geometry, index or identifier evidence, walks the sibling compressions bottom-up and compares the root in fixed time; `blake3VerifyPage` composes this over the whole chunks a paged-in code page covers for section 25.3 rule 2. `blake3ProveChunk` is the reference extraction used at image finalization and in tests. Every verification result is exactly true or false, writes nothing and does not distinguish which input was wrong.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 7.1 makes the build identifier a BLAKE3 hash and section 25.3 rule 2 requires every code page-in to be verified against it with chaining values the loader keeps. A whole-image rehash on every page-in would not meet the kernel's cost or allocation constraints, but an unverified page would destroy code-signing continuity. The tree proof makes verification logarithmic in the image while staying allocation-free in the kernel security module, independent of the bootloader's own BLAKE3 implementation. Tests: reference-vector parity across fill splittings, positive proofs over tree shapes, empty-image behavior, changed-byte and damaged-proof refusals, exact final-chunk behavior and the `CodeImagePager` page-in composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 18, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
