import DocKit

/// DocKit conversion of `NET-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-011 — MP_CAPABLE receiver-token uniqueness is a reference-counted pump index, not a scan or snapshot.", path: "tarwin/decisions/net/net-011-mp-capable-receiver-token-uniqueness-is-a-reference-5ccca760")
enum DecisionNET011MpCapableReceiverTokenUniquenessIs5CCCA760 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MP_CAPABLE receiver-token uniqueness is a reference-counted pump index, not a scan or snapshot. Live non-terminal connections synchronize their key-derived token at the pump rearm boundary, half-open listeners emit exact reserve/release deltas on admission, expiry, reset, promotion and removal, and sessions reserve their receiver token for the whole session lifetime including break-before-make. Session token lookup indexes session ids by token and applies live-subflow/fast-close ambiguity checks only to that candidate set; MP_JOIN adoption indexes immutable key pairs instead of scanning sessions. Only an input SYN carrying subtype 0 draws responder key material at all.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 token uniqueness is needed only when responder key material is drawn or a join token is resolved, while Tarwin §21 fast paths and the workspace performance rule forbid input whose cost grows with unrelated connections, sessions or listeners. Reference counting is required because adoption can legitimately make a connection and its session reserve the same token at once. Listener delta events avoid re-entering the value-type listener while it is being mutated; connection rearm is already the single post-mutation synchronization point, so fallback and terminal-state transitions cannot leak reservations. Since a plain SYN can never emit an MP_CAPABLE SYN/ACK, drawing its responder key was pure side effect; ordinary TCP input remains free of MPTCP key-management cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 577, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
