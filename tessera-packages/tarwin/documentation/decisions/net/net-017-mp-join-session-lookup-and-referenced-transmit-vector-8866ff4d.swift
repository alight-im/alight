import DocKit

/// DocKit conversion of `NET-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-017 — MP_JOIN session lookup and referenced-transmit vector retention use independent…", path: "tarwin/decisions/net/net-017-mp-join-session-lookup-and-referenced-transmit-vector-8866ff4d")
enum DecisionNET017MpJoinSessionLookupAndReferenced8866FF4D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MP_JOIN session lookup and referenced-transmit vector retention use independent class-boxed state rather than weak captures of their pump or worker owners. Listener closures retain only the pump's session join directory, whose token index holds session boxes but never points back at the pump; bridge completion closures retain only the worker's scatter-vector box.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8 requires Embedded Swift, where weak references are unavailable, while section 21.4 driver restarts and interface-generation teardown require network objects to be reclaimable. Strongly capturing the owner inside owner-held listeners or bridge pins would create generation-lifetime retain cycles; duplicating lookup state would risk divergent token admission. A separately owned directory/box preserves one mutable source of truth, exact serialized behavior and acyclic ownership without adding locking or a second policy boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1421, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
