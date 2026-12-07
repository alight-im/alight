import DocKit

/// DocKit conversion of `NET-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-075 — A connection hands its session one event at a time.", path: "tarwin/decisions/net/net-075-a-connection-hands-its-session-one-event-at-6f4bde04")
enum DecisionNET075AConnectionHandsItsSessionOne6F4BDE04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A connection hands its session one event at a time. What a subflow reports to its MPTCP session is taken with `takeMultipathInbound`, `takeMultipathControl(into:)` (the option's body written through a `PacketWriter`), `takeMultipathChecksumFailure`, `takeMultipathAckFact`, `takeTcpRst` and `takeMultipathDataAckCandidate`, each giving the oldest event of its kind or nil; the mappings the peer has acknowledged are dropped by `removeMultipathSubflowAcked`, which gives each data sequence number to a closure; and `discardMultipathEvents` drops every event and every acknowledged mapping in one call, for a session that is closed or resetting the subflow. The pipe consumes these in its loops. The `drain…` forms that return arrays are an extension in `LegacyArrayForms.swift` built on the `take` forms, kept for the tests. `tests/TarwinNetTests/MpScheduler.swift` checks the order of taking, that a discard leaves nothing and that the subflow reports again afterwards, and measures receiving and taking a report against the number held; `MpSubflowEvents.swift` checks the growing queue through its `take` forms.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array. Each drain made an array on every segment of every session subflow, seven of them when only to be thrown away, although the converted queue (NET-066) already gives its events one at a time and the pipe reads them once in order.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Give the pipe the queue itself (it would reach inside the connection's state); a single `take` returning an enum of every kind (the pipe handles the kinds in a fixed order, not arrival order, and the integrity machine is consulted between them); keep the arrays and convert the pipe first (the pipe cannot be converted while its subflows return arrays).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1978, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
