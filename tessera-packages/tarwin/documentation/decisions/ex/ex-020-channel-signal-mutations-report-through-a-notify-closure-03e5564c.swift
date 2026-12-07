import DocKit

/// DocKit conversion of `EX-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-020 — Channel signal mutations report through a notify closure threaded through…", path: "tarwin/decisions/ex/ex-020-channel-signal-mutations-report-through-a-notify-closure-03e5564c")
enum DecisionEX020ChannelSignalMutationsReportThroughA03E5564C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Channel signal mutations report through a notify closure threaded through `send`/`receive`/`close` under the pair lock, exactly like the event and process hooks. The channel providers take the closure from the `ChannelNamespace` boundary rather than inventing it, because the waiter registry is kernel assembly state. Preload and construction pass a no-op: neither end can have waiters before publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Channels mutate READABLE/WRITABLE/PEER_CLOSED inside the pair lock and the spec makes Object.waitAsync the universal readiness mechanism, so without the hook channel waits could never fire; the closure shape follows the established observer-lock ordering rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 702, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
