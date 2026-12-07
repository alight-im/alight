import DocKit

/// DocKit conversion of `DV-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-128 — projectHardwareNode is the single projection from a trusted hardware-registry device to…", path: "tarwin/decisions/dv/dv-128-projecthardwarenode-is-the-single-projection-from-a-f4133e52")
enum DecisionDV128ProjecthardwarenodeIsTheSingleProjectionFromF4133E52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `projectHardwareNode` is the single projection from a trusted hardware-registry device to the DeviceKit registry's diagnostic name and Appendix A.3 properties. PCI identifiers are unsigned numbers: vendor and device come from the low half of the kernel identity word, subsystem vendor and device from its high half, `pci.class` is the full 24-bit class/subclass/programming-interface value, and segment, bus, slot, function and revision are separate facts. Every hardware node also carries `power.wakeCapable` as a boolean. The diagnostic name is derived from the bus location and is never a matching input.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md Appendix A.3 names the PCI properties but does not specify their registry value types or how the packed PCI configuration evidence is split. Numeric properties are the established registry form and make exact, list, range and mask match forms operate on the same evidence; hexadecimal formatting belongs to presentation only. Keeping the full 24-bit class value is required for class matches such as NVMe's `0x010802`. The name is deliberately nonsemantic because DeviceKit.md requires a short diagnostic name but makes typed properties the only match surface. `DeviceKitHardwareProjectionTests` covers every registered PCI fact, exact revision matching and the firmware-node absence of PCI identity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2756, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
