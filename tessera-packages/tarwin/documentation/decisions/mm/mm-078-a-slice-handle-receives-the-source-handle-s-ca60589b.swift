import DocKit

/// DocKit conversion of `MM-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-078 — A slice handle receives the source handle's rights intersected with Memory's…", path: "tarwin/decisions/mm/mm-078-a-slice-handle-receives-the-source-handle-s-ca60589b")
enum DecisionMM078ASliceHandleReceivesTheSourceCA60589B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A slice handle receives the source handle's rights intersected with Memory's default-created rights, for both Shared and CopyOnWrite slices.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A slice derives access to existing bytes rather than creating independent zero-filled authority. Default rights for a new Memory object cannot amplify the rights on the source capability; otherwise a Duplicate-only handle could recover Read or Write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 798, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
