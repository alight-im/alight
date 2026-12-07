import DocKit

/// DocKit conversion of `PD-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-099 — requestStatus() and abort() are calls on the endpoint, not records on the stream: a…", path: "tarwin/decisions/pd/pd-099-requeststatus-and-abort-are-calls-on-the-endpoint-bf7e70c3")
enum DecisionPD099RequeststatusAndAbortAreCallsOnBF7E70C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `requestStatus()` and `abort()` are calls on the endpoint, not records on the stream: a record waits behind the bytes a stuck printer is not taking, and these two exist for exactly that case. Their answers (`portStatus`, `restarted`) are events on the stream, so they are ordered with the bytes. Both are refused while the channel is suspended.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2595, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
