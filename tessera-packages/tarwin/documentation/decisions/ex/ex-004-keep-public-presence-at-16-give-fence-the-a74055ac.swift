import DocKit

/// DocKit conversion of `EX-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-004 — Keep public Presence at 16; give Fence the private type 32.", path: "tarwin/decisions/ex/ex-004-keep-public-presence-at-16-give-fence-the-a74055ac")
enum DecisionEX004KeepPublicPresenceAt16GiveA74055AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep public Presence at 16; give Fence the private type 32. Do not expose it as a public handle type.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Distinguish nontransferable Presence and exportable fences; [object decision](../tarwin-object/decisions.md).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 311, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
