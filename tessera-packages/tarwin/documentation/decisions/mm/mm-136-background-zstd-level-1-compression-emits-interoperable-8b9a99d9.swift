import DocKit

/// DocKit conversion of `MM-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-136 — Background zstd level-1 compression emits interoperable single-segment RFC 8878 frames…", path: "tarwin/decisions/mm/mm-136-background-zstd-level-1-compression-emits-interoperable-8b9a99d9")
enum DecisionMM136BackgroundZstdLevel1CompressionEmits8B9A99D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Background zstd level-1 compression emits interoperable single-segment RFC 8878 frames using only raw blocks, RLE blocks, and compressed blocks with raw literals plus single-symbol RLE sequence tables. A greedy linear-time parse emits independent matches as separate one-sequence compressed blocks and unmatched bytes as raw blocks; matches may reference earlier blocks through the normal zstd window. Match search uses the caller-owned per-worker table, ignores matches shorter than 16 bytes, and never allocates. The decoder accepts exactly that published subset and rejects other zstd features rather than guessing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 requires zstd level 1 for background recompression but does not choose a parse. Level 1 is a speed/quality target, not a mandate to implement optimal parsing or every entropy-table form; a smaller interoperable subset still produces normative zstd frames while preserving §8.2's no-implicit-allocation rule and Tarwin's bounded-performance rule. Rejecting unpublished frame features keeps compressed-pool restoration fail-closed because the kernel itself is the only producer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1190, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
