import DocKit

/// DocKit conversion of `DV-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-108 — Section 19.1 enumerates the devices a device tree describes and does not say which reg…", path: "tarwin/decisions/dv/dv-108-section-19-1-enumerates-the-devices-a-device-e2088dcb")
enum DecisionDV108Section191EnumeratesTheDevicesE2088DCB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.1 enumerates the devices a device tree describes and does not say which `reg` values are register ranges. `firmwarePlatformNodes` (`tarwin-device/Sources/TarwinFirmware/FirmwareMmio.swift`) used to demand that every `reg` translate to root physical space through `simple-bus` parents, so it refused the whole tree of every real board: QEMU's Arm and RISC-V `virt` trees carry `/cpus` (`#size-cells = 0`, `reg` is a processor number), a GIC whose children (v2m frame, ITS) sit under a controller with `ranges` that is not a `simple-bus`, and a PCI host bridge whose children have three address cells. The rule now follows DTSpec 2.3.8 instead of the `compatible` string: (1) a `reg` is memory-mapped only when the parent has one or two address cells and one or two size cells and every bus from there to the root carries `ranges` with one or two address and size cells; any such bus translates, whatever its `compatible`. (2) Otherwise the `reg` is an address local to that bus (a processor number, an I2C address, a PCI function): the node is inventoried with no register range, so no MMIO capability can be made from it, and the tree is rejected only when the property is not a whole number of entries. (3) Below a mapped bus the earlier strictness stays: a register that no `ranges` entry covers, or that two cover, rejects the tree. (4) A node with `device_type = "cpu"` is reported as a processor and the machine inventory marks it kernel-owned, like an interrupt controller, so no device slot is made for it. (5) `firmwareVirtioMmio` still requires exactly one register range, so a `virtio,mmio` node below a bus without `ranges` rejects the snapshot. Verified on built trees and, in parity with the emulator, on the trees QEMU generates for `virt` on aarch64 (GICv2 and GICv3) and riscv64 (`FirmwareBoardTreeTests`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2650, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
