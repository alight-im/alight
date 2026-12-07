import DocKit

/// DocKit conversion of `LD-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-062 — Validate the target section and extent of every dynamic export during section-inventory…", path: "tarwin/decisions/ld/ld-062-validate-the-target-section-and-extent-of-every-4656f7a7")
enum DecisionLD062ValidateTheTargetSectionAndExtent4656F7A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the target section and extent of every dynamic export during section-inventory admission: the symbol target must be a SHT_PROGBITS section with exactly allocated-plus-executable flags, and the symbol value plus size must lie inside that section's memory extent. Type-tag validation remains part of binding because the expected tag is contract-dependent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §6.3 makes every non-null dynamic symbol an exported RIDL function. Native export binding already requires this executable target shape for a queried symbol; admitting unqueried table entries without the same shape lets malformed export bytes ride in signed images outside the native dynamic-symbol representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1042, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
