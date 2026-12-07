import DocKit

/// DocKit conversion of `ST-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-004 — TRFS file clone publishes a key-zero truncate barrier for the destination, then shares…", path: "tarwin/decisions/st/st-004-trfs-file-clone-publishes-a-key-zero-truncate-1e236e3d")
enum DecisionST004TrfsFileClonePublishesAKey1E236E3D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS file clone publishes a key-zero truncate barrier for the destination, then shares the source's newest live immutable page references and publishes the source length in the same anchor. Mappings newer than earlier barriers survive; older destination mappings never bleed through holes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The v1 format has no per-page whiteout, while its copy-on-write references already provide block sharing. A leading barrier is the narrowest way to make destination contents exactly the source contents without copying data or weakening truncate-barrier ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1362, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
