import DocKit

/// DocKit conversion of `DV-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-106 — Section 19.2 gives a driver configuration access \"filtered\" and does not say which registers pass.", path: "tarwin/decisions/dv/dv-106-section-19-2-gives-a-driver-configuration-access-cf5cb2b9")
enum DecisionDV106Section192GivesADriverCF5CB2B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.2 gives a driver configuration access "filtered" and does not say which registers pass. The kernel classifies them itself from the function's own configuration space and the PCI specifications (`PciConfigClassifier`, `tarwin-device/Sources/TarwinDevice/PciConfigClassification.swift`); no driver, manifest or DeviceKit policy can widen the set. Raw-writable: on a type-0 header the command register's enable bits (I/O and memory decode, bus master, memory write and invalidate, parity error response, SERR#, interrupt disable) and the cache line size; the body of a vendor-specific capability (ID 0x09) after its three header bytes; for a type-0 function the PCI Express Device Control register without its initiate-FLR bit and its maximum payload size (the kernel's, since it must agree along the path) and Device Control 2 where the capability's version has it; the body of a vendor-specific extended capability (0x000b) after its two header dwords. A write is admitted only at a classified register's exact offset and width and only when it leaves every bit outside the register's writable mask as it reads. Everything else stays read-only to the driver: a bridge's header (bus numbers and windows are the kernel's), the BARs, expansion ROM and interrupt line (0x10 to 0x3f, refused before the policy is consulted), power management, MSI and MSI-X (reached through `DeviceSlot.setPowerState` and the interrupt calls), function-level reset (the kernel's restart step), designated vendor-specific extended capabilities (their bodies carry CXL and similar platform state), and ACS, ATS, PRI and PASID, which the IOMMU side owns. A capability whose stated length reaches into another capability or out of its area opens nothing. A function whose identifier reads all-ones, whose capability chain loops, points below 0x40 or outside the space, or whose registers exceed the caller's storage gets no configuration space at all (`FilteredSlotConfigSpace.init?(classifying:)` returns nil and the calls answer as for a node without one): refusing is safe, guessing is not. The walk is bounded by the capability count the space can hold and reads each capability header a fixed number of times, so its cost depends on the function alone. `probePciFunction` (`TarwinFirmware`) now finds ACS through the same bounded scan and records the ACS, ATS, PRI and PASID locations in `PciFunctionEvidence.securityCapabilities`; an extended chain it cannot parse yields no list and no ACS evidence (FZ-019: the earlier walk read past the space at offset 0xffc).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2623, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
