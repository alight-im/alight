import DocKit

/// DocKit conversion of `NET-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-085 — A pump's last rendered transport state of each live connection is TcpStateTable…", path: "tarwin/decisions/net/net-085-a-pump-s-last-rendered-transport-state-of-1c3793ec")
enum DecisionNET085APumpSLastRenderedTransport1C3793EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A pump's last rendered transport state of each live connection is `TcpStateTable` (`tarwin-net/Sources/TarwinNet/TcpStates.swift`, compiled by `check-kernel-profile.sh`): the connection key admitted through the shared `WordMap` owns one value word holding the stable storage spelling of `TcpState`. Upsert has exactly the dictionary-store semantics the pump's transition index needs, removal is explicit when the connection leaves the connection table, storage is validated on formatting and attachment, and `move(into:)` carries every key and state into larger owner storage. `TcpState` itself moved out of `TcpConnection.swift` so the value and table compile in the kernel profile while the unconverted connection keeps its state machine. `TcpStateMap` in `LegacyArrayForms.swift` is the hosted owner sized exactly once to the pump's connection-table capacity: overflow is a connection-accounting bug, never growth. `tests/TarwinNetTests/TcpStateTable.swift` checks the table against a dictionary through churn, replacement, movement and storage validation, and measures snapshot cost among 64 and 131072 connections.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 renders endpoint state transitions to waiters and completions, while the kernel profile (AC-008, NET-036) allows no dictionary. `NetPump` keyed the snapshots in a Swift dictionary, so every transition comparison depended on hosted allocation and hashing outside the owner's memory. Exact connection-table capacity suffices because only live connections have snapshots and the connection table already bounds them.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the dictionary (not expressible in the profile). Grow the hosted table independently of the connection table (a second failure policy and no meaning for a state without a connection). Scan all states for transitions (cost grows with unrelated connections). Store the enum by tag-and-payload layout rather than explicit words (an implementation detail rather than a stable owner-storage spelling).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 566, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
