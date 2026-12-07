import DocKit

/// DocKit conversion of `PD-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-133 — A native xHCI UsbHostEnvironment separates kernel resources from peer-service transport.", path: "tarwin/decisions/pd/pd-133-a-native-xhci-usbhostenvironment-separates-kernel-a0fde91d")
enum DecisionPD133ANativeXhciUsbhostenvironmentSeparatesKernelA0FDE91D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A native xHCI `UsbHostEnvironment` separates kernel resources from peer-service transport. `NativeUsbHostEnvironment` is constructed with the exact register-aperture length from the DeviceRoot record used to create its slot; it requires exactly one MMIO range and maps that length with device-register attributes. It acquires the slot's own IOMMU domain. When the slot exposes one wired interrupt the driver uses it; when it exposes none the driver allocates one MSI/MSI-X vector; any other inventory is refused and its handles are closed. A USB DMA allocation is a page-rounded device-shareable Memory object mapped read/write by the driver and pinned once as a bidirectional IOVA span, because xHCI control structures, rings and transfer buffers are both read and written by the controller. The contiguity `UsbDmaMemory` promises is in IOVA space, which that mapping supplies; physical contiguity is not required. Interior DMA accesses are page-indexed and bounded to a live allocation. Release closes the DmaBuffer before the CPU unmap and Memory close, placing §19.4 rule 3's synchronous IOTLB/device-ATC invalidation before page reuse. Input, sensor and client stream construction and wakeups remain behind `NativeUsbPeers`, supplied by the family/session transport.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 and §19.4 define the slot and DMA operations but not how a concrete xHCI driver process composes them, and DeviceKit §10.2/§13.2 do not make service discovery part of a device slot. Passing aperture length at construction follows DV-123 rather than probing past hardware registers. One vector is sufficient because the portable controller uses one event-ring interrupter. Page-indexed lookup keeps interior ring/TRB accesses constant-time while retaining exact bounds. The peer boundary prevents the kernel-resource adapter from inventing a second input/sensor/session contract. `NativeUsbHostTests` cover exact call sequences, MSI allocation, bounded interior DMA access, malformed kernel mappings, failure unwinding, release order and peer delegation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2896, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        In the markdown source this row begins inside the preceding physical line rather than at a line start; the conversion keeps it as its own decision row because its identifier and row marker are explicit.
        """#)
    }
}
