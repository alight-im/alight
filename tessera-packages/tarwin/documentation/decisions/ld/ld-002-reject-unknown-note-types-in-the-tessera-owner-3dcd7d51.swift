import DocKit

/// DocKit conversion of `LD-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-002 — Reject unknown note types in the Tessera owner namespace; notes of other owners remain…", path: "tarwin/decisions/ld/ld-002-reject-unknown-note-types-in-the-tessera-owner-3dcd7d51")
enum DecisionLD002RejectUnknownNoteTypesInThe3DCD7D51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reject unknown note types in the `Tessera` owner namespace; notes of other owners remain outside this profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The format defines exactly types 1–7. An unknown Tessera note may carry semantics this loader cannot enforce, so ignoring it is unsafe.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 525, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
