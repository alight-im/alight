import DocKit

/// DocKit conversion of `DV-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-151 — ACPI IORT PCI enumeration composes IOMMU translation evidence into machine inventory…", path: "tarwin/decisions/dv/dv-151-acpi-iort-pci-enumeration-composes-iommu-translation-4206fd9e")
enum DecisionDV151AcpiIortPciEnumerationComposesIommu4206FD9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI IORT PCI enumeration composes IOMMU translation evidence into machine inventory through `FirmwareIortSet`: the complete immutable table is validated and indexed once, with unknown node types, SMMUv1/v2 units, chained translation targets, malformed mappings anywhere in the table and duplicate segment claims poisoning the whole table, while overlapping DMA input coverage of one root complex refuses that root complex alone as ambiguous firmware. Rows are validated whole before lookup: exact input arithmetic, output streams confined to 32 bits, single mappings covering exactly their input base, and interrupt-terminating mappings to ITS groups validated but never treated as DMA rows. A failed table is representable evidence whose every translation is `malformed`; valid rows are searched binary in input-sorted disjoint order per segment. `MachinePciHost` carries the set as `.iort` evidence, so requesters arriving under one `(unit, stream)` pair are aliases in one inseparable group, identical stream numbers at distinct units remain separate, a requester outside every row or behind a malformed table has no coverage, and one uncovered member uncovers its whole hardware group.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19 makes DMA isolation a precondition of device authority, while ACPI IORT leaves whole-table interpretation and group formation to the platform. Validating the immutable table once prevents per-requester answers from depending on different slices of contradictory firmware evidence; making malformed evidence explicit lets enumeration continue without granting identity DMA; and unit-scoped stream aliasing matches the architecture rather than inventing a machine-wide stream namespace. The indexed resolver is vector-tested against the per-requester reader and benchmarked flat at the 256-row per-node mapping cap. Stream-to-unit programming and register-window reservation remain trusted-platform integration obligations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 184, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
