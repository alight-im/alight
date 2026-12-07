import DocKit

/// DocKit conversion of `NET-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-008 — Listener input walks intrusive registration-order links instead of sorting the listener…", path: "tarwin/decisions/net/net-008-listener-input-walks-intrusive-registration-order-links-b81ec447")
enum DecisionNET008ListenerInputWalksIntrusiveRegistrationOrderB81EC447 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Listener input walks intrusive registration-order links instead of sorting the listener registry per packet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21 fast-path input must not allocate or scan unrelated state for every TCP segment. Registration order is semantic when overlapping low-level listeners exist, so intrusive links preserve it without per-packet sorting. Multipath token inventory has its own protocol-evidence boundary in NET-011.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 574, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
