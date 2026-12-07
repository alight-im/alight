import DocKit

/// DocKit conversion of `HK-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-005 — Hosted IPC footprint charges each channel direction's exact allocated receive-queue…", path: "tarwin/decisions/hk/hk-005-hosted-ipc-footprint-charges-each-channel-direction-s-75a20717")
enum DecisionHK005HostedIpcFootprintChargesEachChannel75A20717 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted IPC footprint charges each channel direction's exact allocated receive-queue storage — payload ring, message-length records and fixed grant slots — to the sole live process family able to reach the receiving endpoint. Aliases in one process count once; endpoint sharing across processes, a queued endpoint grant, or no live process family inserts a non-process external owner and prevents private charging. Ownership is recomputed with memory-object families at syscall and process-cleanup boundaries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes IPC buffers in process footprint but does not say whether sender or receiver owns a channel queue. The receiving endpoint is the only endpoint whose owner can drain that directional storage, so sole-receiver-family charging is the narrowest ownership rule that follows the same liveness test as memory-object backing. The spec is silent for endpoint handles in kernel transit, so they remain externally owned until delivery rather than inventing a user owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 988, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
