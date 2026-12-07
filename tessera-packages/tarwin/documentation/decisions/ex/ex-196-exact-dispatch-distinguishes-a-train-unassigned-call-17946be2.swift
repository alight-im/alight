import DocKit

/// DocKit conversion of `EX-196` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-196 — Exact dispatch distinguishes a train-unassigned call number (InvalidArgument) from an…", path: "tarwin/decisions/ex/ex-196-exact-dispatch-distinguishes-a-train-unassigned-call-17946be2")
enum DecisionEX196ExactDispatchDistinguishesATrainUnassigned17946BE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exact dispatch distinguishes a train-unassigned call number (`InvalidArgument`) from an assigned number with no provider in the composition (`Unsupported`); both are returned before copying a tail block or invoking a provider. Copy failure or malformed tail geometry is `InvalidArgument`, while insufficient dispatcher scratch is `Internal` because the caller cannot influence the kernel's scratch size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.2 requires exact errors but does not name separate handling for these two not-callable cases. The split preserves the difference between a number outside the train ABI and a hole in kernel composition without exposing either as a successful or provider-defined result.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2955, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
