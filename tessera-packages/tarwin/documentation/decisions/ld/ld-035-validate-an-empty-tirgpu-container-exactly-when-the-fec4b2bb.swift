import DocKit

/// DocKit conversion of `LD-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-035 — Validate an empty .tirgpu container exactly: when the loader-record GPU entry count is…", path: "tarwin/decisions/ld/ld-035-validate-an-empty-tirgpu-container-exactly-when-the-fec4b2bb")
enum DecisionLD035ValidateAnEmptyTirgpuContainerExactlyFEC4B2BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate an empty `.tirgpu` container exactly: when the loader-record GPU entry count is zero, a present section must have a zero binary count and be exactly the 16-byte TGPU header, with no trailing bytes. Do not infer the nonempty binary table's unstated entry-index or offset widths; full nonempty validation remains outside the loader until TVISA defines them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §22.7 defines the `.tirgpu` parts but does not state every nonempty binary-table field width needed for a faithful parser. The empty case is fully determined because no entry can be referenced and no code or line table exists; accepting trailing bytes or orphaned binaries would admit bytes outside the wire container.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1012, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
