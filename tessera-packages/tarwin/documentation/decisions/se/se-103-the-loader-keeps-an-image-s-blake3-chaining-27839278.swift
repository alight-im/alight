import DocKit

/// DocKit conversion of `SE-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-103 — The loader keeps an image's BLAKE3 chaining values as the complete binary tree in…", path: "tarwin/decisions/se/se-103-the-loader-keeps-an-image-s-blake3-chaining-27839278")
enum DecisionSE103TheLoaderKeepsAnImageS27839278 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The loader keeps an image's BLAKE3 chaining values as the complete binary tree in inorder positions in `Blake3ChainTable`: chunk leaf `i` occupies position `2i`, every subtree root occupies the odd position fixed by the left-complete split, and an image of `n` chunks occupies exactly `2n-1` caller-pinned values. `blake3FillChainTable` validates geometry and exact backing before its first write, hashes the image once at load/finalization with iterative fixed storage and stores every subtree chaining value with the root flag clear. `Blake3ChainTable.proof` is the production pager's extraction operation: it recomputes only path shape and positions, copies the canonical bottom-up sibling sequence, reads no image byte and runs no compression. Wrong-sized tables, empty/out-of-image ranges and out-of-image chunks produce no partial proof.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-102 fixed the canonical proof but still left the loader without the chaining-value representation section 25.3 rule 2 requires it to keep. Recomputing siblings from image bytes on page-in would cost image-sized I/O and reread the very storage whose mutation verification must detect. The complete inorder table is the minimum full-tree representation and makes extraction logarithmic index arithmetic. Tests: `Blake3Tests` chain-table parity across tree shapes, tamper verification, exact-before-write backing refusal, malformed geometry, high-bit chunk-count refusal and extraction cost on a 16 MiB image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 8, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
