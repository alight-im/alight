import DocKit

/// DocKit conversion of `HK-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-009 — Hosted channel-pair metadata charges one ChannelPair allocation stride separately from…", path: "tarwin/decisions/hk/hk-009-hosted-channel-pair-metadata-charges-one-channelpair-35e66fc7")
enum DecisionHK009HostedChannelPairMetadataChargesOne35E66FC7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted channel-pair metadata charges one `ChannelPair` allocation stride separately from endpoint object headers and queue backing storage. Ownership is the union of live endpoint reachability families: the stride is private only when every live endpoint resolves to the same single process; cross-process endpoints or an endpoint grant queued in IPC make it external, while a dead endpoint contributes no owner and cannot capture the pair record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint but does not divide channel payload state from handles or IPC buffers. The pair record is neither a movable endpoint header nor receive-queue storage: it is the fixed shared state that makes the two endpoints one channel. Union-of-live-endpoint ownership is the narrowest rule tied to actual reclamation authority, because a surviving sole endpoint owner can still use and close the pair while shared or in-transit endpoints cannot honestly be charged to one process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 992, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
