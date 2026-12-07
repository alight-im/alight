import DocKit

/// DocKit conversion of `EX-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-052 — Locally initiated MP_FASTCLOSE uses RFC 8684 option R: the session immediately stops…", path: "tarwin/decisions/ex/ex-052-locally-initiated-mp-fastclose-uses-rfc-8684-option-e19a80ef")
enum DecisionEX052LocallyInitiatedMpFastcloseUsesRfcE19A80EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Locally initiated MP_FASTCLOSE uses RFC 8684 option R: the session immediately stops accepting data and each attached subflow owes a TCP RST carrying MP_FASTCLOSE with the peer's key. A publication refusal retains that subflow's obligation for a later service cycle; a successful publication resets and detaches it. The pump's fast-close result means the operation was accepted, not that every reset was already published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.5 permits option R as an immediate connection teardown without the ACK variant's FASTCLOSE_WAIT retransmission state. Per-subflow pending obligations preserve the required signal when the bounded egress queue applies backpressure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 744, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
