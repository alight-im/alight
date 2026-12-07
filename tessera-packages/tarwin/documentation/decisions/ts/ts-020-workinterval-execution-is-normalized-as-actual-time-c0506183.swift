import DocKit

/// DocKit conversion of `TS-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-020 — WorkInterval execution is normalized as actual time multiplied by actual capacity…", path: "tarwin/decisions/ts/ts-020-workinterval-execution-is-normalized-as-actual-time-c0506183")
enum DecisionTS020WorkintervalExecutionIsNormalizedAsActualC0506183 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        WorkInterval execution is normalized as actual time multiplied by actual capacity divided by reference capacity. Capacity may exceed the reference; faster CPUs therefore charge proportionally more reference-CPU work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 requires history-guided core and frequency selection but not a normalization rule. Charging only elapsed nanoseconds would undercount work done on faster cores and choose too little capacity for later intervals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 662, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
