import DocKit

/// DocKit conversion of `DV-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-153 — ACPI IVRS PCI enumeration composes AMD IOMMU coverage into machine inventory through…", path: "tarwin/decisions/dv/dv-153-acpi-ivrs-pci-enumeration-composes-amd-iommu-coverage-82bd7122")
enum DecisionDV153AcpiIvrsPciEnumerationComposesAmd82BD7122 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI IVRS PCI enumeration composes AMD IOMMU coverage into machine inventory through `FirmwareIvrsSet`: the complete immutable table is validated and indexed once using the conservative shape of the per-requester reader `firmwareAmdVi` — IVHD register windows 16 KiB-aligned inside the architectural address space; endpoint, alias and range entries; special interrupt-source entries; and no unity-mapped memory blocks, unknown entries, unterminated ranges or pass-through settings on coverage the kernel would honor. Structural failure is representable evidence whose every translation is `malformed`, so enumeration still lists the machine while refusing slots firmware cannot isolate. A duplicated or overlapping endpoint claim is ambiguous only for the requester it doubly covers, an endpoint entry with pass-through settings faults only the endpoint it names, and a device-table index firmware assigns to an I/O APIC or HPET is explicit non-endpoint use. Endpoint coverage normalizes once into disjoint rows preserving the scanner's ordering rule for the idempotent all-endpoints entry, so translation is a bounded binary search per IVHD block. Legacy and extended descriptions of one unit must agree on unit, ATS shape and device-table index; distinct units claiming one requester make that requester ambiguous. During ECAM inventory `.ivrs` evidence treats requesters firmware delivers under one `(unit, device-table index)` pair as aliases in one inseparable group, while identical indices at different units never join, and an uncovered or malformed member uncovers its whole hardware group.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19 makes DMA isolation a precondition of device authority, while ACPI IVRS leaves table validation, entry interpretation and hardware-group composition to the platform. Whole-table validation prevents per-requester answers from depending on contradictory slices of one immutable table; confining duplication and pass-through failure to exactly the affected requester preserves valid firmware evidence without guessing; and unit-scoped device-table-index aliasing matches the architecture rather than inventing a machine-wide index namespace. The indexed resolver is vector-tested against `firmwareAmdVi` and benchmarked at thousands of endpoint rows. IVRS unit register reservation and programming, interrupt-remapping composition and execution on physical x64 firmware remain trusted-platform integration obligations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 150, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
