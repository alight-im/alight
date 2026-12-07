import DocKit

/// DocKit conversion of `LT-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-019 — SubmissionRing writes a record and never enters the kernel.", path: "tarwin/decisions/lt/lt-019-submissionring-writes-a-record-and-never-enters-the-d672ec74")
enum DecisionLT019SubmissionringWritesARecordAndNeverD672EC74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SubmissionRing` writes a record and never enters the kernel. Each submission returns whether the kernel's reader has declared itself idle (Appendix A.4); a full ring is the error `ShouldWait`. `LibTessera.portFlush(port)` is `Port.enter` with deadline zero, whose `Timeout` (nothing was ready) is not an error of a flush.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.5 says LibTessera writes operations and the kernel consumes them when a thread calls `Port.enter`, but not who decides when to enter. A writer that entered by itself would put a system call back on the path the ring removes, and would need the gate and the port handle inside every submission; a batch of submissions followed by one wait is the intended use, and the returned flag is the A.4 signal for the case where no wait follows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2191, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
