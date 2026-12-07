import DocKit

/// DocKit conversion of `DV-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-158 — probePciFunction retains the exact function-level reset capability offsets it decodes…", path: "tarwin/decisions/dv/dv-158-probepcifunction-retains-the-exact-function-level-reset-9e67c971")
enum DecisionDV158ProbepcifunctionRetainsTheExactFunctionLevel9E67C971 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `probePciFunction` retains the exact function-level reset capability offsets it decodes during enumeration, and `MachineInventory.pciResetRoutes` publishes the complete reset route of every function that has one. The inventory computes exclusive secondary-bus reset eligibility bottom-up from the indexed parent-bridge topology after ACS, aliasing and multifunction evidence have formed IOMMU groups: a secondary-bus reset is admitted only when every function below that bridge belongs to the requesting function's own group. A bus shared with another isolation group has no such route, while a function-level route remains exact even when bus reset is inadmissible. Restart composition therefore builds `PciFunctionReset` from the enumeration transaction itself rather than rescanning the capability list of a function that may already be failed or reset. Physical platform reset mechanisms remain platform-driver obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19 makes device reset part of mediated device authority, and DV-115 fixed the reset sequence, but the route evidence — which capability offsets apply and whether the bridge's secondary bus is exclusive to the function's isolation group — was rediscovered at restart time from a function that the failure or the reset itself may already have mutated. Enumeration is the one transaction where the machine's PCI evidence is known whole, so the route must be published there; computing exclusivity only after IOMMU groups form matches the isolation contract, because a shared bus reset would disturb another group's devices. Tests: `MachineInventoryTests` function-level, exclusive-bus and shared-bus cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 135, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
