import DocKit

/// DocKit conversion of `OB-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-080 — s steps one processor while every other stays held: the stub arms the step in the…", path: "tarwin/decisions/ob/ob-080-s-steps-one-processor-while-every-other-stays-a3ae6741")
enum DecisionOB080SStepsOneProcessorWhileEveryA3AE6741 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `s` steps one processor while every other stays held: the stub arms the step in the stepped processor's registers on the board, `DebugStopBoard.step` lets that processor alone leave `hold`, and it enters `hold` again from the trap after one instruction (`stepped`). The stepping processor is the thread of the last `Hc` (`selectRunThread`), any thread when `Hc0` or `Hc-1`. The stopping processor's own step uses `withdraw` and `publish`. A debugger that leaves during a step withdraws it; a processor that takes a step trap with no stop in force takes the arming out itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 says the stub "stops all CPUs while connected"; a step that released every processor would let the machine run on between two instructions of the stepped one. LLDB selects the thread with `Hc` before `s` when the stub offers no `vCont`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 470, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
