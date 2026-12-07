import DocKit

/// DocKit conversion of `MM-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-137 — Compression and recompression frame scratch may be larger than the exact logical frame…", path: "tarwin/decisions/mm/mm-137-compression-and-recompression-frame-scratch-may-be-larger-6a69c3ff")
enum DecisionMM137CompressionAndRecompressionFrameScratchMay6A69C3FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compression and recompression frame scratch may be larger than the exact logical frame plus tags; the implementation slices and uses only the required prefix. Callers therefore provide one maximum-size pinned per-worker scratch for tagged and untagged pages without allocating or resizing per operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 compresses allocation tags with their page and §8.2 forbids implicit kernel allocation, but the exact shape of caller-owned scratch is unspecified. A larger fixed buffer contains the smaller untagged frame exactly, so requiring equality would force redundant duplicate scratch or per-page allocation without improving isolation; the authenticated logical size still bounds every byte read and written.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1191, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
