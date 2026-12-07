import DocKit

/// DocKit conversion of `TS-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-031 — Job-freeze visibility is an independent userReturnStopped bit in the scheduler slot.", path: "tarwin/decisions/ts/ts-031-job-freeze-visibility-is-an-independent-userreturnstopped-ffefb3c7")
enum DecisionTS031JobFreezeVisibilityIsAnIndependentFFEFB3C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job-freeze visibility is an independent userReturnStopped bit in the scheduler slot. It is set only when the architecture reaches the user-return boundary, never by Job.freeze while kernel execution continues; wake, QoS propagation and migration preserve it, pull balancing does not treat the thread as runnable work, and only the job-thaw composition clears it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 requires frozen processes to use no CPU and stop at the next return to user space but does not say how the job owner communicates that boundary to the scheduler. An independent bit avoids conflating freeze with sleep or IPC waits, while carrying it in migration prevents a frozen thread from becoming runnable merely by changing CPUs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 672, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
