import DocKit

/// DocKit conversion of `GP-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-026 — Mosaic blit source resolution returns a trusted retained-source proof, never bare pixels or a texture alone.", path: "tarwin/decisions/gp/gp-026-mosaic-blit-source-resolution-returns-a-trusted-retained-7e71bf71")
enum DecisionGP026MosaicBlitSourceResolutionReturnsA7E71BF71 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Mosaic blit source resolution returns a trusted retained-source proof, never bare pixels or a texture alone. The proof names the wire-local image, client, authenticated context and live device epoch; portable software and hosted Metal execution each re-check all four facts against the destination grant before checking exact BGRA8 dimensions/format and disjoint backing. The resolver remains responsible for liveness, read retention and view/backing-alias facts that portable execution cannot inspect. A mismatched proof is definite non-submission before any destination byte is written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay requires a blit source to be a separately retained readable image in the same context with disjoint backing, exact size and format, but does not define the registry boundary at which those facts compose. A closure returning only memory or a texture forced each backend either to trust an invisible resolver completely or to treat the numerical source ID as authority. The narrow proof carries only identities already trusted at grant setup, preserves the backend-specific backing checks and adds no allocation or lookup cost to the execution path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1299, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
