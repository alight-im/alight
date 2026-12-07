import DocKit

/// DocKit conversion of `IP-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-069 — A caller whose call was queued (no donation) sleeps on the object wait table keyed by…", path: "tarwin/decisions/ip/ip-069-a-caller-whose-call-was-queued-no-donation-204471f0")
enum DecisionIP069ACallerWhoseCallWasQueued204471F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A caller whose call was queued (no donation) sleeps on the object wait table keyed by its channel end, for READABLE or PEER_CLOSED, and collects when woken; while a message that is not its reply is at the head of its end it waits for PEER_CLOSED and its deadline only. The call holds a reference to its end from start to end. A thread makes one synchronous call at a time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The reply of a queued call arrives as a channel message, which already raises READABLE through the object wait path; no second wake mechanism is needed, and the reference keeps the end valid if the handle is closed during the call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1799, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
