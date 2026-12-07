import DocKit

/// DocKit conversion of `SE-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-005 — Keep each train's revocation list as sorted, duplicate-free sets of image build…", path: "tarwin/decisions/se/se-005-keep-each-train-s-revocation-list-as-sorted-d418f1b8")
enum DecisionSE005KeepEachTrainSRevocationListD418F1B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep each train's revocation list as sorted, duplicate-free sets of image build identifiers and signer-role certificate serials, use binary search at load, and install only a same-or-later train's list that is a superset of the list it replaces.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 requires revocation lists to ship with every train and be enforced at load but does not define their in-kernel representation or update rule. Sorted sets keep lookup proportional to the list rather than the image, and monotone replacement prevents an update from silently un-revoking either an image or any certificate in its chain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 503, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
