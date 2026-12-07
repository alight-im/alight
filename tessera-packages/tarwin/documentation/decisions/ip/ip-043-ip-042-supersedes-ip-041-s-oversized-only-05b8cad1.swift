import DocKit

/// DocKit conversion of `IP-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-043 — IP-042 supersedes IP-041's oversized-only fallback boundary.", path: "tarwin/decisions/ip/ip-043-ip-042-supersedes-ip-041-s-oversized-only-05b8cad1")
enum DecisionIP043Ip042SupersedesIp041S05B8CAD1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IP-042 supersedes IP-041's oversized-only fallback boundary. The complete request-shape validation remains exactly as IP-041 states, but any otherwise valid request may use the ordered channel path when direct donation is unavailable; oversize is only one such case. No-waiter inline requests therefore queue rather than failing, while malformed, response-shaped, event-shaped, cross-transaction, same-end and unbound submissions remain InvalidArgument.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 makes direct switching conditional on a waiting server but still defines Channel.call as sending a message and waiting for its reply. Rejecting an inline request solely because no server thread is currently parked would make correct service use racy and would not protect any transport invariant, whereas queueing preserves the FIFO path that a later Service.receive can drain. This clarification reconciles IP-041's malformed-input rule with IP-042's no-current-donation-target case without widening the kinds of bytes accepted as service requests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1529, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
