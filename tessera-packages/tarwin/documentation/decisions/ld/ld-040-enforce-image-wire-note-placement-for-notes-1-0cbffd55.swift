import DocKit

/// DocKit conversion of `LD-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-040 — Enforce IMAGE-WIRE note placement for notes 1 and 2: each complete note record must…", path: "tarwin/decisions/ld/ld-040-enforce-image-wire-note-placement-for-notes-1-0cbffd55")
enum DecisionLD040EnforceImageWireNotePlacementFor0CBFFD55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce IMAGE-WIRE note placement for notes 1 and 2: each complete note record must begin after the end of every PT_LOAD file extent rounded up to the target page size, placing it in non-loaded file pages. Note 1 is enforced before signing as well as in signed images; note 2 is enforced whenever present.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE requires notes 1 and 2 to be outside all page-rounded load file ranges so executable file pages and proof-tree bytes remain canonical. A note header or owner field inside a rounded load page violates the placement even when its descriptor starts later, so the complete note record is the validation unit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1020, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
