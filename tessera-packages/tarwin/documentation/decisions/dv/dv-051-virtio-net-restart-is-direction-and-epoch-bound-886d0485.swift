import DocKit

/// DocKit conversion of `DV-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-051 — Virtio-net restart is direction- and epoch-bound per hardware queue.", path: "tarwin/decisions/dv/dv-051-virtio-net-restart-is-direction-and-epoch-bound-886d0485")
enum DecisionDV051VirtioNetRestartIsDirectionAnd886D0485 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net restart is direction- and epoch-bound per hardware queue. Already published transmit frames are never republished by the driver: the network interface keeps not-yet-published transmit work in its own queues, completes already published frames as in-flight loss after the old domain drains so TCP and ordinary network recovery handle them, reclaims receive postings, and resumes both directions under a newer epoch. The driver owner stops old-epoch admission, preserves the exact publication-order inventory nondestructively for pin/drain reconciliation, and installs a fresh empty ring only after that reconciliation under the newer epoch. Malformed completion evidence breaks the owner closed without forgetting pins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.6 says network transmit queues are kept and resumed, with TCP retransmitting whatever was lost in flight, but does not define the driver/network boundary or receive-buffer restoration. The network interface is the owner of packet pins and the only component that can distinguish not-yet-published queued work from device in-flight loss; driver-level replay after its recovery would reuse memory whose ownership had already been reclaimed. Exact driver publication order is still necessary to reconcile drain and prove that no stale-epoch request reaches the replacement ring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1159, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
