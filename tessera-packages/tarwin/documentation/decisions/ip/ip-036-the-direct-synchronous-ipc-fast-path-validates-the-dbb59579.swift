import DocKit

/// DocKit conversion of `IP-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-036 — The direct synchronous IPC fast path validates the service wire transaction before…", path: "tarwin/decisions/ip/ip-036-the-direct-synchronous-ipc-fast-path-validates-the-dbb59579")
enum DecisionIP036TheDirectSynchronousIpcFastPathDBB59579 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The direct synchronous IPC fast path validates the service wire transaction before donation or reply delivery: a request must be at least the 24-byte v1 header, carry the submitted nonzero transaction, and have RESPONSE/ERROR/EVENT clear; a reply must carry the same transaction, RESPONSE set and EVENT clear. ERROR remains valid on replies. Oversized but otherwise valid service messages still fall back to the channel path rather than being rejected as malformed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 10.2 defines the service wire header and transaction matching, while Tarwin section 16.4 defines the kernel fast path but not which layer enforces their relationship. Enforcing the transaction/routing bits at the direct-switch boundary prevents a malformed or cross-transaction message from occupying a donated scheduling context, while leaving size selection to the existing inline/channel split preserves large-service-message semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1413, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
