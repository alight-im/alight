import DocKit

/// DocKit conversion of `VM-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-018 — Firmware flattened device trees are encoded from typed value nodes through one…", path: "tarwin/decisions/vm/vm-018-firmware-flattened-device-trees-are-encoded-from-typed-640f39db")
enum DecisionVM018FirmwareFlattenedDeviceTreesAreEncoded640F39DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Firmware flattened device trees are encoded from typed value nodes through one deterministic DTSpec v0.4/version-17 writer. Names are bounded and sibling/property names are unique, memory-reservation input is sorted but must be disjoint, all multi-byte fields are explicit big-endian bytes, and the structure block ends exactly at its published limit. The PCIe host-bridge node is generated only from explicit ECAM, 32-bit MMIO and interrupt-controller extents or phandles; it publishes the architectural bus-zero ECAM size, one PCI memory range, the full 32-slot INTx swizzle, coherence, and an identity bus-zero requester-ID `msi-map` only when the caller supplies the MSI controller. GICv3 and ITS nodes use exact explicit frames, convert architectural SPI INTIDs to the binding's zero-based interrupt numbers, and nest ITS beneath the GIC translation node rather than inventing machine addresses.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 23.4 and 24 require in-kernel interrupt controllers and a guest-visible PCIe/virtio machine, but DTSpec and the PCI device-tree bindings—not the Tarwin spec—define this firmware encoding. A single writer keeps endianness and token layout out of individual device builders. Rejecting overlapping reservations is necessary because the reserve map has no priority rule. Keeping frame addresses caller-supplied prevents firmware from conferring ownership on memory the machine composer never placed; the present 32-bit PCI window faithfully reflects the implemented BAR decoder rather than advertising unsupported 64-bit translation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 328, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
