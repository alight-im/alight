import DocKit

/// DocKit conversion of `TS-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-097 — At most BootstrapCPU.deadlineResidentLimit (64) threads whose base class is Deadline…", path: "tarwin/decisions/ts/ts-097-at-most-bootstrapcpu-deadlineresidentlimit-64-threads-c5cb72e3")
enum DecisionTS097AtMostBootstrapcpuDeadlineresidentlimit64ThreadsC5CB72E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        At most `BootstrapCPU.deadlineResidentLimit` (64) threads whose base class is Deadline reside on one CPU; creation, deadline admission and migration import past that fail as insufficient resources. Other classes are limited only by queue capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Accounting visits every Deadline resident to replay period boundaries, so that set must stay bounded for the ≤ 20 µs critical sections of §12.9. Under the 90% utilization cap of §12.3, 64 realtime threads on one CPU leave each under 1.5% of it; the SMP coordinator places further Deadline threads on other CPUs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1608, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
