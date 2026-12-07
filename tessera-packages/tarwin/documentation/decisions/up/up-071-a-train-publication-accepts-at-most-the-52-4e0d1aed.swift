import DocKit

/// DocKit conversion of `UP-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-071 — A train publication accepts at most the 52 delta base volumes of the signed train window.", path: "tarwin/decisions/up/up-071-a-train-publication-accepts-at-most-the-52-4e0d1aed")
enum DecisionUP071ATrainPublicationAcceptsAtMost4E0D1AED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train publication accepts at most the 52 delta base volumes of the signed train window. More bases refuse the publication before a base, boot set or image byte is read or written; the release machinery must choose the recent bases it means to carry rather than having every retained volume become another signed edition. Bases inside the window keep UP-052's behavior, including duplicate-root folding, and devices outside every published base still take the whole image exactly as §29.1 provides. Test: `TrainPublishTests.deltaBasesAreBoundedByTheSignedTrainWindow`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says a device takes the whole image when no delta from its snapshot is published, but does not bound how many bases a publisher keeps deltas from. An unbounded input made release cost, output objects and mirror storage grow with however many old volumes happened to be passed, while silently truncating that input would hide which fleet generations lost their delta. The signed train window is the one bounded train-history contract already shared by the kernel and the publisher, so it is the natural publication window; full-image installation remains the specified interoperable path outside it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 134, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
