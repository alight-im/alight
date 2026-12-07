import DocKit

/// DocKit conversion of `OB-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-104 — receiveDebugNetworkTransportFrame returns whether a protocol interrupt byte arrived…", path: "tarwin/decisions/ob/ob-104-receivedebugnetworktransportframe-returns-whether-a-421ea0fa")
enum DecisionOB104ReceivedebugnetworktransportframeReturnsWhetherA421EA0FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `receiveDebugNetworkTransportFrame` returns whether a protocol interrupt byte arrived while the debugger owned a running machine. The function performs no stop itself and emits no protocol bytes for that byte; the architecture polling loop owns the stop-board operation, and the later synchronous all-CPU stop enters through `machineStoppedDebugNetworkTransport`, which alone publishes the stop reply.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-103 hid the byte pump's `.interrupted` result inside the network wiring, so a network debugger's control-C could never stop the machine even though the serial composition implements that protocol operation. The boundary cannot call the stop board itself: stopping may mean sending architecture interrupts, capturing the polling processor and waiting in a composition-specific way. Returning the exact event keeps the division of responsibility explicit without letting the byte pump acknowledge a stop that has not happened.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3081, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
