import DocKit

/// DocKit conversion of `LD-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-063 — Validate the placement of every dynamic export: its entry value is aligned to 16 bytes…", path: "tarwin/decisions/ld/ld-063-validate-the-placement-of-every-dynamic-export-its-8195358c")
enum DecisionLD063ValidateThePlacementOfEveryDynamic8195358C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the placement of every dynamic export: its entry value is aligned to 16 bytes and its target section is byte-for-byte contained in an executable read-only PT_LOAD with matching file and virtual displacements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §5 and §17.2 require function entries to be 16-byte aligned, with their type tag and landing-pad bytes immediately before the entry. Native export binding already uses an RX load and file/virtual correspondence when validating a queried entry; universal section admission must not let unqueried exports name bytes outside that executable representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1043, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
