import DocKit

/// DocKit conversion of `NET-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-066 — What a subflow reports to its MPTCP session between two services is MpSubflowEvents…", path: "tarwin/decisions/net/net-066-what-a-subflow-reports-to-its-mptcp-session-37a17f59")
enum DecisionNET066WhatASubflowReportsToIts37A17F59 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What a subflow reports to its MPTCP session between two services is `MpSubflowEvents` (`tarwin-net/Sources/TarwinNet/MpSubflowEvents.swift`, compiled by `check-kernel-profile.sh`): six rings in one block of words the owner supplies, one per kind of event (mappings of payload received, MPTCP control options with their body as wired, MP_TCPRST, acknowledgment facts, DATA_ACK values, data sequence numbers whose checksum failed), each with its own capacity. Reporting and taking an event are constant; a full kind refuses the event and changes nothing; a control body longer than a TCP option can carry is refused; a control event is taken into a `PacketWriter` and stays queued when the writer has no room. What to do when a kind is full (drop the segment unacknowledged so the peer resends, or fold acknowledgment facts) is the converted connection's choice, since only it knows whether the segment can still be refused. `MpSubflowEventQueue` in `LegacyArrayForms.swift` is the growing form the connection uses until it is converted; it doubles the kind that filled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 puts TCP, and with it MPTCP subflows, in the kernel, and the kernel profile (AC-008, NET-036) allows no allocation. The connection kept six arrays, one of them of arrays of bytes, appended per segment and replaced on every drain, so every multipath segment could allocate. Separate capacities keep a burst of one kind (acknowledgment facts arrive with every segment) from taking the room of a rare one (a reset).
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        One ring of tagged records (a drain of one kind would have to skip the others, and one kind could starve another). Keeping control options as slices of the received packet (the packet is gone before the session is served).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1969, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
