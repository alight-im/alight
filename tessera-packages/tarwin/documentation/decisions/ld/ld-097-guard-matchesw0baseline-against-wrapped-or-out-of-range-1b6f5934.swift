import DocKit

/// DocKit conversion of `LD-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-097 — Guard matchesW0Baseline against wrapped or out-of-range input buffers via…", path: "tarwin/decisions/ld/ld-097-guard-matchesw0baseline-against-wrapped-or-out-of-range-1b6f5934")
enum DecisionLD097GuardMatchesw0baselineAgainstWrappedOrOut1B6F5934 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Guard matchesW0Baseline against wrapped or out-of-range input buffers via relocationExtent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Every other wire reader rejects non-extent input; the baseline matcher read raw memory and faulted on adversarial pointers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1228, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
