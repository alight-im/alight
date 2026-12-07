import DocKit

/// DocKit conversion of `LD-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-088 — Validate CFI location advancement against the function extent: in every FDE instruction…", path: "tarwin/decisions/ld/ld-088-validate-cfi-location-advancement-against-the-function-d0777a47")
enum DecisionLD088ValidateCfiLocationAdvancementAgainstTheD0777A47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate CFI location advancement against the function extent: in every FDE instruction stream, the cumulative row location — primary `advance_loc` deltas and `advance_loc1/2/4` operands scaled by the CIE code-alignment factor — must never exceed the FDE `address_range`, with overflow rejected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.3 requires CFI exact at every instruction of the function; a row location beyond the function's extent describes instructions the function does not have, so the stream cannot be exact and the image is not unwindable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1091, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
