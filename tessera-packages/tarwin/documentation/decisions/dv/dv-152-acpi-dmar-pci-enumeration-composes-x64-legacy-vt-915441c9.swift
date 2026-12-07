import DocKit

/// DocKit conversion of `DV-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-152 — ACPI DMAR PCI enumeration composes x64 legacy VT-d coverage into machine inventory…", path: "tarwin/decisions/dv/dv-152-acpi-dmar-pci-enumeration-composes-x64-legacy-vt-915441c9")
enum DecisionDV152AcpiDmarPciEnumerationComposesX64915441C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI DMAR PCI enumeration composes x64 legacy VT-d coverage into machine inventory through `FirmwareVtdSet`: the complete immutable table is validated and indexed once using the conservative shape of the per-requester reader `firmwareVtd` — exact header, checksum, address-width, reserved-field and single-DRHD structure; direct endpoint scopes or INCLUDE_PCI_ALL; interrupt-source scopes; and no reserved-memory or unknown structures. Structural failure is representable evidence whose every translation is `malformed`, so enumeration still lists the machine while refusing slots firmware cannot isolate. A requester identifier firmware assigns to an I/O APIC or HPET is never endpoint coverage, even under INCLUDE_PCI_ALL. Direct endpoint rows are sorted once and answered by binary search; duplicating one endpoint scope makes exactly that requester's coverage ambiguous without inventing doubt about distinct validated endpoints. Because legacy VT-d translation keeps the requester identifier itself, `.vtd` evidence adds no stream aliases during ECAM inventory: covered functions keep the groups their PCI isolation evidence implies, an uncovered or ambiguous member uncovers its whole inseparable hardware group, and a malformed table refuses every function behind the host.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19 makes DMA isolation a precondition of device authority, while ACPI DMAR leaves table validation, scope interpretation and hardware-group composition to the platform. Whole-table validation avoids answering different requesters from inconsistent slices of one immutable table; confining duplication to the duplicated requester preserves valid firmware evidence without guessing; and keeping I/O APIC/HPET identifiers out of endpoint coverage prevents INCLUDE_PCI_ALL from becoming authority over non-PCI interrupt sources. The indexed resolver is vector-tested against the per-requester reader and benchmarked near the 64 KiB table bound. AMD IVRS coverage, VT-d unit register reservation and programming, interrupt-remapping composition and execution on physical x64 firmware remain trusted-platform integration obligations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 179, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
