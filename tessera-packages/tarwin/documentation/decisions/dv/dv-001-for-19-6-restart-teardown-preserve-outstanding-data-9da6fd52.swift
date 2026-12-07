import DocKit

/// DocKit conversion of `DV-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-001 — For §19.6 restart teardown, preserve outstanding data-path requests first, then quiesce…", path: "tarwin/decisions/dv/dv-001-for-19-6-restart-teardown-preserve-outstanding-data-9da6fd52")
enum DecisionDV001For196RestartTeardownPreserve9DA6FD52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For §19.6 restart teardown, preserve outstanding data-path requests first, then quiesce interrupts, revoke MMIO, retire DMA and reset; resume in the order block replay, network queues, then one stream-overrun notification. Every teardown/resume primitive is idempotent and an uncertain result remains at that step for retry rather than rolling back or advancing optimistically. Removal performs best-effort fencing but always completes pending operations with `DeviceRemoved`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification fixes what must survive but not the exact serialization of the coordinator or the behavior of an uncertain hardware operation. This order never grants a replacement while old device access can remain active, and idempotent retry is the only safe meaning of an acknowledgement that may have been lost after the hardware acted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1067, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
