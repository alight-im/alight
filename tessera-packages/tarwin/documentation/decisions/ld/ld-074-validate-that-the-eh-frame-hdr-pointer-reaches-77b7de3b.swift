import DocKit

/// DocKit conversion of `LD-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-074 — Validate that the .eh_frame_hdr pointer reaches .eh_frame: with an absolute or…", path: "tarwin/decisions/ld/ld-074-validate-that-the-eh-frame-hdr-pointer-reaches-77b7de3b")
enum DecisionLD074ValidateThatTheEhFrameHdr77B7DE3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate that the `.eh_frame_hdr` pointer reaches `.eh_frame`: with an absolute or pc-relative, non-indirect encoding, the decoded target must lie inside the paired `.eh_frame` section's image extent. Other application bases pass structural validation only because the format does not fix their runtime base inside the image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 makes `.eh_frame_hdr` an index of `.eh_frame`. An absolute or pc-relative pointer outside the frame section cannot name the CFI stream at all; validating the two forms whose base is fixed catches dangling indexes without inventing meaning for implementation-defined bases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1054, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
