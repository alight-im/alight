import DocKit

/// DocKit conversion of `MM-183` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-183 — Background zstd level-1 compression emits single-segment RFC 8878 frames whose…", path: "tarwin/decisions/mm/mm-183-background-zstd-level-1-compression-emits-single-segment-230e459c")
enum DecisionMM183BackgroundZstdLevel1CompressionEmits230E459C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Background zstd level-1 compression emits single-segment RFC 8878 frames whose compressed blocks carry Huffman-coded literals (one tree per frame, sent with the first block that uses it and reused treeless afterwards, single stream up to 1,023 literals and four streams above) and FSE-coded sequences with repeat offsets. Each block holds at most 128 sequences and chooses per table the cheapest of the predefined distribution, the single-symbol form and a transmitted distribution of accuracy log 6; a block or literals section that would not shrink is emitted raw. The parse is greedy and linear: one counting pass sizes the literal code, the second emits, both probing the most recent offset before the caller-owned 4,096-entry match table. The decoder accepts exactly this subset (raw or Huffman literals, predefined, single-symbol or transmitted tables with accuracy log at most 6, no dictionaries, no checksums) and refuses everything else. All encoder tables live in a caller-owned `ZstdWorkspace` held beside the match table in `MemoryBackingProviders`, so the encoder needs about 2 KiB of kernel stack and the decoder, whose tables stay on the fault path's stack, about 3 KiB (x64 Embedded release frames). This supersedes MM-136 and the block-form sentence of MM-004.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 requires zstd level 1 so that cold pages shrink further than LZ4 left them. The MM-136 subset had no entropy coding, so its frames were almost never smaller than the LZ4 block and background recompression never took effect. Entropy-coded literals and sequences are what give level 1 its ratio; measured on 4 KiB and 16 KiB pages of text-like and record-like data the frames are about a third to a half smaller than the LZ4 blocks and within about 10–25% of the reference encoder at level 1. Accuracy log 6 and 128-sequence blocks bound every table to fixed storage (§8, no allocation) and §8.3 bounds the stack, which is why the tables are caller-owned. Refusing unpublished features keeps the fault path from interpreting bytes this kernel never wrote.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1692, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
