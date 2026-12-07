import DocKit

/// DocKit conversion of `NET-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-010 — Automatic MPTCP adoption is a pump event drained by connection id.", path: "tarwin/decisions/net/net-010-automatic-mptcp-adoption-is-a-pump-event-drained-b2a8bb47")
enum DecisionNET010AutomaticMptcpAdoptionIsAPumpB2A8BB47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Automatic MPTCP adoption is a pump event drained by connection id. `NetWorker` reverse-indexes stream connection ids to endpoint objects and applies exactly those events in a pass, while operation-level queries retain the lazy adoption check as a compatibility fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 kernel fast paths and the workspace performance rule forbid a network pass whose cost grows with unrelated endpoint objects. Adoption is the only asynchronous pump fact that changes endpoint binding shape, and it is already keyed by the connection whose handshake completed; carrying it as an event preserves exact semantics without scanning listeners, datagrams, tunnels or plain streams. The fallback keeps synchronous seams correct when adoption preceded endpoint object binding, as accepted-stream creation can.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 576, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
