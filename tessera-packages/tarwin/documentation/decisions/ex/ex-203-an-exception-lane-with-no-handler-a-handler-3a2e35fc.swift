import DocKit

/// DocKit conversion of `EX-203` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-203 — An exception lane with no handler, a handler that cannot take the message, or an answer…", path: "tarwin/decisions/ex/ex-203-an-exception-lane-with-no-handler-a-handler-3a2e35fc")
enum DecisionEX203AnExceptionLaneWithNoHandler3A2E35FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An exception lane with no handler, a handler that cannot take the message, or an answer of unhandled passes control to the next lane. A thread told to stop while waiting ends exception delivery as thread termination, not as a handler answer and not as an unhandled crash. The edge oracle treats a missing event for a declared lane as a failed offer so conformance evidence is total, but production routing still decides the real offer failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 says delivery proceeds until a handler resumes or terminates the thread but does not say what a dead or full handler means; leaving the faulting thread asleep behind one would let a broken handler suspend crash processing forever. The stopped-thread distinction follows section 11.5: an already terminating thread is not a second crash. Cost is bounded by the lanes up to the answer (`ExceptionEdgeBenchmarks`), never by unrelated processes or exception history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3016, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
