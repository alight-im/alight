import DocKit

/// DocKit conversion of `NET-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-084 — Per-flow departure pacing state is FlowPacerTable…", path: "tarwin/decisions/net/net-084-per-flow-departure-pacing-state-is-flowpacertable-tarwin-8ebc0512")
enum DecisionNET084PerFlowDeparturePacingStateIs8EBC0512 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per-flow departure pacing state is `FlowPacerTable` (`tarwin-net/Sources/TarwinNet/Pacing.swift`, compiled by `check-kernel-profile.sh`): the flow key admitted through the shared `WordMap` owns two value words, the byte-per-second rate and the next departure, and scheduling uses exactly `FlowPacer`'s no-credit-banking saturating arithmetic in place. Admission of a full table fails without changing it, inserting an admitted key again changes nothing, removal is backward-shift deletion, and `move(into:)` carries every key and both pacing words into larger owner storage. `FlowPacerMap` in `LegacyArrayForms.swift` is the hosted owner that starts at sixteen flows and doubles only when admission does not fit; `NetPump` uses it for connection, listener and datagram pacing, preserving the dictionary behavior of disarmed state created at first datagram use and rate changes only for registered transport objects. `tests/TarwinNetTests/FlowPacing.swift` checks parity with the inline pacer, idempotent admission, refusal and moving, and measures scheduling among 64 and 131072 flows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.5 makes pacing part of the kernel transmit fast path, while the kernel profile (AC-008, NET-036) allows no dictionary or array. The pump keyed `FlowPacer` values in Swift dictionaries, so every paced packet depended on hosted allocation and hashing outside the owner's memory. A keyed open-addressed table costs one probe independently of unrelated flows; two value words suffice because pacing has no other per-flow state.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the dictionaries (not expressible in the profile). Size the table from the connection count alone (datagram, ICMP and multicast flows are paced too). Scan all pacers on every packet (cost grows with unrelated flows). Bank credit in the table (that would change the pacing law rather than only where its words live).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1987, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
