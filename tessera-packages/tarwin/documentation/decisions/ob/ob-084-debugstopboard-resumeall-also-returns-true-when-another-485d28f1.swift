import DocKit

/// DocKit conversion of `OB-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-084 — DebugStopBoard.resumeAll also returns, true, when another processor has begun a new…", path: "tarwin/decisions/ob/ob-084-debugstopboard-resumeall-also-returns-true-when-another-485d28f1")
enum DecisionOB084DebugstopboardResumeallAlsoReturnsTrueWhen485D28F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DebugStopBoard.resumeAll` also returns, true, when another processor has begun a new stop before every processor of the old one was seen to leave.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A processor that leaves a stop at a breakpoint stops the machine again at once, and processors are held for it while the resumer still counts held processors: on the rv64 and aarch64 machines the count never read zero and the resume gave up. The resumer is one of the processors the new stop waits for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 474, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
