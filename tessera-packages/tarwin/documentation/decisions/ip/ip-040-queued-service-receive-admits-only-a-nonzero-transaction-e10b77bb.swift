import DocKit

/// DocKit conversion of `IP-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-040 — Queued Service.receive admits only a nonzero-transaction request-shaped head message.", path: "tarwin/decisions/ip/ip-040-queued-service-receive-admits-only-a-nonzero-transaction-e10b77bb")
enum DecisionIP040QueuedServiceReceiveAdmitsOnlyAE10B77BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Queued Service.receive admits only a nonzero-transaction request-shaped head message. Response-shaped, event-shaped, malformed or short input remains in the channel FIFO with its handles and copy-on-write snapshot ownership unchanged for ordinary Channel.read; it is not consumed as a service request and does not fabricate a service error. Admission is checked after copying the head payload for inspection but before handle installation or queue removal, so rejection is atomic from the channel owner's point of view.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 makes Service.receive the server side of service transport but does not define how the server drains messages that used the ordinary channel fallback, nor how non-request traffic already present on a bound channel is treated. Consuming malformed or response-shaped bytes would destroy observable channel input and could hide a response meant for transaction matching or Channel.read; leaving it queued preserves FIFO ownership while allowing valid fallback requests to carry the exact transaction needed for Service.reply.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1526, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
