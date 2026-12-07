import DocKit

/// DocKit conversion of `RC-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-017 — A compactor recompression pass executes at most 32 candidate blocks and reports every…", path: "tarwin/decisions/rc/rc-017-a-compactor-recompression-pass-executes-at-most-32-10e03355")
enum DecisionRC017ACompactorRecompressionPassExecutesAt10E03355 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A compactor recompression pass executes at most 32 candidate blocks and reports every committed source/replacement pair in fixed inline storage (`executeRecompressionPass`). Failed candidates stay as LZ4 and are the pass cursor so they are never retried within the pass; successful candidates are never used as cursors because they leave the LZ4 age index. A pass that spends its whole budget cannot claim candidate exhaustion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires zstd recompression of long-unused pages but does not define the walk. The segment's age index already orders candidates coldest-first; the cursor rule is what keeps the bounded pass proportional to the candidates attempted while preserving exact owner-retargeting evidence. The object owner whose reference the pool consumed must be moved to the reported replacement before the serialized memory operation ends; clone sharers keep independent references. Tests: `CompactorExecutionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2990, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
