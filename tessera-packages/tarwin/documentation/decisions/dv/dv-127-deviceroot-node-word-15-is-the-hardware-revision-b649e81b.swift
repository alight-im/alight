import DocKit

/// DocKit conversion of `DV-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-127 — DeviceRoot node word 15 is the hardware revision: the low eight bits of the PCI…", path: "tarwin/decisions/dv/dv-127-deviceroot-node-word-15-is-the-hardware-revision-b649e81b")
enum DecisionDV127DevicerootNodeWord15IsTheB649E81B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceRoot node word 15 is the hardware revision: the low eight bits of the PCI class/revision register at configuration offset 8 for a PCI function, and zero for a bus with no revision fact. `HardwareDevice` carries it as a first-class byte, `enumerateMachine` separates it from the upper class/subclass/prog-if bits instead of discarding them, and the record's previously reserved word carries it to the DeviceKit manager.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md Appendix A.3 registers `pci.revision` as a matchable hardware property, while Tarwin.md §19.1 requires the privileged inventory rather than driver-reported facts. The PCI register at offset 8 is one class/revision register: bits 8–31 encode class, subclass and programming interface and bits 0–7 encode the revision ID. Reusing the reserved fixed-record word keeps version 1 at its existing 64/66-word shape and lets older readers ignore the fact, while a revision zero remains distinguishable only in the ordinary PCI sense because the location already names the bus. The machine inventory test proves the simulated NIC's revision survives enumeration, and the DeviceRoot kernel-path test proves word 15 carries a nonzero revision through the registry into the snapshot record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2740, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
