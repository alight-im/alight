import DocKit

/// DocKit conversion of `IP-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-039 — Ring Channel.call response matching validates the candidate write before consuming its…", path: "tarwin/decisions/ip/ip-039-ring-channel-call-response-matching-validates-the-432a73c0")
enum DecisionIP039RingChannelCallResponseMatchingValidates432A73C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring Channel.call response matching validates the candidate write before consuming its transaction: endpoint and Write resolution, response-transaction probe, kernel-copied handle-list bounds, live/unique/Transfer validation, and only then exact transaction removal. An accepted response never enters the destination FIFO; the provider copies bytes into the original caller's pinned output, moves handles directly or drops undeliverable grants, and finishes the reserved port operation through a port-koid boundary. Loopback replies whose caller and server are one process keep successful handle names in place as the serialized net effect of remove-and-reinstall, while error and undeliverable loopback handles are still dropped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 requires transaction-matched asynchronous calls and exact handle movement, but does not specify how response routing composes channel writes, two process tables, or completion-port ownership. Consuming a transaction before transport validation would let an invalid write destroy an unrelated live call; consuming it after validation but before user-memory copying preserves exactly-once ownership while avoiding kernel buffering. Same-process preservation is valid only because the table lock makes removal and reinstallation indivisible and because no intermediate state is observable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1416, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
