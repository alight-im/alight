import DocKit

/// DocKit conversion of `PN-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-013 — Backtraces follow frame records only inside the stack bounds they are given, require…", path: "tarwin/decisions/pn/pn-013-backtraces-follow-frame-records-only-inside-the-stack-6449e4b8")
enum DecisionPN013BacktracesFollowFrameRecordsOnlyInside6449E4B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Backtraces follow frame records only inside the stack bounds they are given, require every caller's frame to lie above its callee's, may cross once from an interrupt stack to the stack it interrupted, strip pointer-authentication bits from return addresses, and stop at the capture slot's frame capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The stack being walked belongs to a kernel that has just violated an invariant. A walker that trusts it can fault inside the panic path or loop; these rules make it terminate without reading outside the stacks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2777, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
