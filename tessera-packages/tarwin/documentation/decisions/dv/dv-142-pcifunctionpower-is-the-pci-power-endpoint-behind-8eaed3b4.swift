import DocKit

/// DocKit conversion of `DV-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-142 — PciFunctionPower is the PCI power endpoint behind DeviceSlot.setPowerState: enumeration…", path: "tarwin/decisions/dv/dv-142-pcifunctionpower-is-the-pci-power-endpoint-behind-8eaed3b4")
enum DecisionDV142PcifunctionpowerIsThePciPowerEndpoint8EAED3B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PciFunctionPower` is the PCI power endpoint behind `DeviceSlot.setPowerState`: enumeration parses the PCI Power Management capability fail-closed, exposes exactly D0 for a function without it, adds D3hot plus advertised D1/D2 for a valid capability, and adds D3cold only when the platform power domain isolates exactly the slot's group. PMCSR PowerState writes preserve wake/data-control bits but write zero to PME_Status; a shallower nonzero transition passes through D0 inside the one serialized operation rather than violating the PCI direction rule; bus writes complete only after the mandatory D2/D3hot delays and exact readback, with configuration-readiness time after a D3hot-to-D0 soft reset. Platform power-up completion includes its own power stabilization and configuration-readiness delay. `probePciFunction` carries the validated facts as `PciFunctionEvidence.powerFacts` and fails malformed power evidence closed to D0; machine-inventory composition still adds D3cold only from trusted power-domain evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.2 requires `setPowerState` through PCI power management and ACPI/device-tree power domains but does not define the PCI register sequence or the boundary between bus power and domain power. Keeping the direction rule and mandatory delays in one endpoint prevents every composition from cutting power before D3hot is actually reached or publishing D0 while configuration accesses still retry. Preserving wake/data control keeps power transitions from destroying orthogonal wake policy; writing PME_Status zero avoids clearing a latched wake event as a side effect. Tests: `TarwinDeviceTests/PciPowerTests`, including exact ordering through the generic controller, soft-reset readiness, unsupported-capability refusal and constant-cost idle-poll evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2953, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
