import DocKit

/// DocKit conversion of `MM-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-004 — Background zstd level-1 frames use standard single-segment zstd framing with raw or RLE…", path: "tarwin/decisions/mm/mm-004-background-zstd-level-1-frames-use-standard-single-891ac4f4")
enum DecisionMM004BackgroundZstdLevel1FramesUse891AC4F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Background zstd level-1 frames use standard single-segment zstd framing with raw or RLE blocks; incompressible pages remain in their prior LZ4 compressed block rather than growing beyond one resident page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The normative gain is compression under pressure. Publishing a larger zstd frame would defeat reclamation; raw/RLE blocks are valid zstd blocks and never create a private format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 593, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
