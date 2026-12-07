import DocKit

/// DocKit conversion of `BO-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-104 — Structural handoff admission has a checked API through admitHandoff, with exact public…", path: "tarwin/decisions/bo/bo-104-structural-handoff-admission-has-a-checked-api-through-0dade4c1")
enum DecisionBO104StructuralHandoffAdmissionHasAChecked0DADE4C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Structural handoff admission has a checked API through `admitHandoff`, with exact public failure evidence for malformed block bytes, train-window refusal, memory-map malformation and each uncovered owned extent. Coverage of the block, memory-map bytes, boot set, first 4 KiB of the kernel image and event log is piecewise across sorted disjoint entries of the required kinds rather than requiring one descriptor per object. The optional readers remain only for compositions that deliberately collapse every structural refusal into the terminal bad-boot path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 and Appendix A.1 require the kernel to validate the immutable handoff before using it, while BO-101 already chooses extent-covering ownership proof; what they do not define is how a composition surfaces each structural refusal instead of collapsing every failure into the terminal bad-boot path. Exact public evidence keeps malformed bytes, train-window refusal, map malformation and missing ownership distinguishable; carrying the piecewise coverage rule through the checked API prevents a conforming adjacent-descriptor map from being refused merely because it is not one descriptor per object. Tests: `HandoffReaderTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3103, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
