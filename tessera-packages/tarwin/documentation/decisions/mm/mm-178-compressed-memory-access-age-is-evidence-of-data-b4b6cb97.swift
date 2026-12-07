import DocKit

/// DocKit conversion of `MM-178` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-178 — Compressed-memory access age is evidence of data use, not of pool representation.", path: "tarwin/decisions/mm/mm-178-compressed-memory-access-age-is-evidence-of-data-b4b6cb97")
enum DecisionMM178CompressedMemoryAccessAgeIsEvidenceB4B6CB97 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compressed-memory access age is evidence of data use, not of pool representation. Fault-driven decompression refreshes a block; background LZ4-to-zstd recompression and swap write-out do not. A successful zstd replacement inherits the exact age of its source block, and a replacement that cannot be published leaves the original block's age unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.6 and 13.7 make coldness the input to background recompression and encrypted swap but do not define whether codec conversion is an access. Treating maintenance as use would repeatedly make long-unused pages hot without any process or fault touching them, defeating both mechanisms and distorting swap ordering. Carrying age across representation preserves the page's actual use history while keeping representation ownership atomic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1596, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
