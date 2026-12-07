import DocKit

/// DocKit conversion of `AH-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-006 — The hosted counter counts nanoseconds of the host's monotonic clock; a machine may…", path: "tarwin/decisions/ah/ah-006-the-hosted-counter-counts-nanoseconds-of-the-host-793195a5")
enum DecisionAH006TheHostedCounterCountsNanosecondsOf793195A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted counter counts nanoseconds of the host's monotonic clock; a machine may instead be created with a manual counter that moves only through `advanceCounter`. The per-CPU deadline comparator is one-shot and is checked at delivery points; `waitForInterrupt` sleeps no later than the deadline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 asks for an invariant counter; the manual form gives tests exact time without sleeping.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2014, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
