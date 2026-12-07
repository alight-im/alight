import DocKit

/// DocKit conversion of `PW-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-090 — A description that states no form (no chassis-type, profile 0) is unspecified: not handheld, not mobile.", path: "tarwin/decisions/pw/pw-090-a-description-that-states-no-form-no-chassis-b2afe2a2")
enum DecisionPW090ADescriptionThatStatesNoFormB2AFE2A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A description that states no form (no `chassis-type`, profile 0) is `unspecified`: not handheld, not mobile. A `chassis-type` that is not one string or is stated twice, a string outside DTSpec v0.4's list, a FADT with a wrong signature, length or checksum and a reserved profile are refused with a reason, and the caller holds the machine as `unspecified` knowing the description said something unread. The devicetree read ends at the root's first child node.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Treating an unstated machine as handheld would make every server without the property Critical for want of a skin zone (PW-010), and offering connected standby there would wake a machine nobody carries. A value guessed from a damaged table could turn skin protection off on a device that is held. Root properties precede child nodes in a flattened tree, so stopping there makes the read independent of the tree's size (measured on 16 and 16,000 nodes).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1874, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
