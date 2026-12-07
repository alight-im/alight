import DocKit

/// DocKit conversion of `DV-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-143 — Transparent-restart containment starts at the failure decision even when the old driver…", path: "tarwin/decisions/dv/dv-143-transparent-restart-containment-starts-at-the-failure-e023b916")
enum DecisionDV143TransparentRestartContainmentStartsAtTheE023B916 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent-restart containment starts at the failure decision even when the old driver process is still being terminated. A crash already has process end, while a watchdog hang, IOMMU fault or replacement start failure orders process termination and kernel containment together; replacement admission remains gated on both the exact process-end event and containment completion for the exact lease epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.6 says the kernel revokes MMIO and DMA mappings, quiesces interrupts and resets the device when the watchdog declares a driver hung; it does not make process exit a precondition. Waiting for exit would leave a hung or partially failed process with device authority during the kill delivery window. Keeping the second gate for the replacement is still necessary because the old process identity and its resources must be gone before another instance receives the group.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3039, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
