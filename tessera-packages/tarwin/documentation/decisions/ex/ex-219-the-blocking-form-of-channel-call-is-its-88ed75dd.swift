import DocKit

/// DocKit conversion of `EX-219` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-219 — The blocking form of Channel.call is its own restart primitive in the edge oracle.", path: "tarwin/decisions/ex/ex-219-the-blocking-form-of-channel-call-is-its-88ed75dd")
enum DecisionEX219TheBlockingFormOfChannelCall88ED75DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The blocking form of `Channel.call` is its own restart primitive in the edge oracle. Because a handle name is never zero, the form is operand-selected by the port word (IP-056) and cannot appear in the number-only primitive table: `syscallChannelCallPrimitive` resolves it from the operand and `syscallChannelCallShape` resolves the execution shape the same way. The primitive finishes with the operation result on a reply or peer close, as Timeout on a passed deadline, re-collects on a wake without a reason, stays parked under a job freeze, ends without a user result on termination and finishes as Cancelled on cancellation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The number-only oracle classified the call as an asynchronous submission for every operand, so the blocking form had no restart semantics an implementation could be scored against even though it parks for the reply, deadline, cancellation or peer close. Cancellation is part of the wait contract of IP-050 and IP-056, not an added relaxation. Tests: `BlockingEdgeTests.testChannelCallPrimitiveIsOperandSelectedAndCancellable`, `RestartTests.testChannelCallShapeIsSelectedByThePortWord` and `RestartableBlockingTests.testBlockingChannelCallEndsOnReplyDeadlineAndCancellation`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 77, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
