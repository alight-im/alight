import DocKit

/// DocKit conversion of `PD-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-026 — A driver package of mine becomes a DeviceKit driver by one Driver conformer that takes…", path: "tarwin/decisions/pd/pd-026-a-driver-package-of-mine-becomes-a-devicekit-22164523")
enum DecisionPD026ADriverPackageOfMineBecomes22164523 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A driver package of mine becomes a DeviceKit driver by one `Driver` conformer that takes, at construction, a package-defined slot-grant protocol (for the clocks `ClockSlot`: the slot's register range, its port block, its interrupt) plus the port and key its interrupt is bound to. `start` resolves `DriverContext.slot()` through that protocol and registers the family on its own node. The package publishes its `DriverManifestEntry` (match dictionaries, families, power capabilities), not a whole `DriverPackageManifest`. Interrupt notifications are handed to the conformer by the process's port loop (`interruptDelivered()`), which acknowledges the device before completing the interrupt.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 8.2 gives a driver its slot as an opaque handle and section 9 turns it into registers and interrupts, but the call that resolves a `DeviceSlotHandle` is the driver runtime's (libtessera), which does not exist yet; a protocol at that seam makes joining them a linking exercise. The package-kind, module-profile and reproducibility facts of a package manifest belong to the build pipeline, not to driver source.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2342, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
