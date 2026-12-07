import DocKit

/// DocKit conversion of `EX-189` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-189 — The owner a scheduler WorkInterval checks is its kernel object's koid: any handle…", path: "tarwin/decisions/ex/ex-189-the-owner-a-scheduler-workinterval-checks-is-its-ad6507c8")
enum DecisionEX189TheOwnerASchedulerWorkintervalChecksAD6507C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The owner a scheduler `WorkInterval` checks is its kernel object's koid: any handle carrying the right the operation needs may declare intervals (`write`) or change membership (`manage`), including a correctly transferred handle. The creator process is not remembered as a second authority.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 says the owner declares an interval but section 9 makes capability handles the only authority; remembering a creator would be an ambient authority the object model does not define.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 979, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
