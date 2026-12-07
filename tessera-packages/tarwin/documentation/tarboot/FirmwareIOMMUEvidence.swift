import DocKit

/// Conceptual guide to the firmware DMA-isolation evidence tarboot accepts
/// before it issues a platform-admission token.
@DocPage(title: "tarboot firmware IOMMU evidence", path: "tarwin/tarboot/firmware-iommu-evidence")
enum TarbootFirmwareIOMMUEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 5.2 makes an IOMMU covering every DMA-capable device a platform-admission row, not a driver-load convenience. On UEFI systems tarboot cannot infer that isolation from a marketing capability bit or from the presence of one remapping unit. It reads the firmware's own DMA-remapping description before boot services are abandoned and requires that description to prove complete coverage. A malformed, ambiguous or partial table is absence of evidence and fails closed.
        """#)

        DocText("One architectural witness").docHeading(1).tocID("one-witness")

        DocText(#"""
        Exactly one architectural witness may answer the row for a machine: Intel's DMAR, AMD's IVRS, Arm's IORT or RISC-V's RIMT. Requiring exactly one is deliberate. Multiple witnesses leave firmware free to describe a machine twice with different coverage, and tarboot does not choose which contradictory description to believe. A missing witness, a duplicate table in the validated ACPI hierarchy, a bad checksum, unreachable memory or truncation is refusal evidence rather than a partial pass.
        """#)

        DocText(#"""
        DMAR, IVRS and RIMT are read together with MCFG because their coverage claims are meaningful only against the PCI segment inventory firmware actually publishes. IORT and RIMT describe Arm and RISC-V platform devices as well as PCI roots, so their node graphs themselves carry the coverage relation. In every case tarboot asks one question: does every DMA requester firmware names have translation before it can reach memory?
        """#)

        DocText("Coverage is a set property").docHeading(1).tocID("coverage-set")

        DocText(#"""
        Coverage is mathematical requester coverage, not textual table shape. Firmware may split one contiguous requester space into several mapping records and need not serialize those records in ascending address order. tarboot therefore evaluates the set of PCI requester IDs, not the convenience of the encoding. Ordered tables are accepted in one streaming pass; unordered tables are evaluated in a fixed 8-KiB bitmap covering the architecturally fixed 16-bit PCI requester space. DMAR and IVRS PCI segments are accumulated in the same kind of fixed segment bitmap while their unit lists are read, exactly as RIMT root-complex segments are, so validating every MCFG segment never rescans the table. RIMT mappings name IOMMUs by byte offset, so tarboot first copies the exact ascending node boundaries into caller-pinned scratch sized from the table being validated; target references then use binary indexed lookup, and PCIe-function IOMMUs are looked up after an in-place index sort. Validation performs linear passes over firmware bytes plus indexed searches and never allocates hidden memory or rescans the whole node array once per mapping.
        """#)

        DocText(#"""
        Architecture-specific encoding details are part of the contract. IORT's Number of IDs field is the architecture's inclusive-end encoding, so a complete requester space is base zero and count 0xffff. RIMT's field is an ordinary count, so the same space is base zero and count 0x10000. Treating either encoding as the other would manufacture a hole at the top of the requester space or accept overrun as coverage. The tests exercise behavior across those boundaries rather than copying constants into expectations.
        """#)

        DocText("Generation and target matter").docHeading(1).tocID("generation")

        DocText(#"""
        Coverage by the wrong generation of hardware is not coverage for Tarwin. IORT mappings whose destination is an SMMUv1 or SMMUv2 node do not satisfy the mandatory SMMUv3 row even when every requester identifier is nominally mapped. A mapping whose destination bypasses translation, malformed node references, zero-sized mapping sets or a PCI root that leaves requesters uncovered are all negative evidence. RISC-V's one narrow exception is architectural: an IOMMU implemented as a PCIe function may be the one requester left unmapped because that function is not DMA the IOMMU translates.
        """#)

        DocText("Admission boundary").docHeading(1).tocID("admission-boundary")

        DocText(#"""
        The result is one normalized fact, `iommuCoversAll`, in `PlatformFacts`. It is evidence only at the instant firmware tables are validated. tarboot does not infer that devices later discovered by drivers are covered unless the original platform description already includes their requester space. That is why partial descriptions fail during platform admission instead of becoming per-driver surprises after boot. The typed refusal remains `iommuCoverageMissing` regardless of which architectural witness was absent or incomplete; the witness-specific details belong in measurements and diagnostics, not in divergent admission policy.
        """#)

        DocText(#"""
        The raw SoC path is intentionally different because flattened device trees have no architectural property that enumerates every DMA-capable device. The verified chain's `tarwin,iommu-covers-all` declaration therefore remains necessary, but it is no longer blind text: tarboot also validates the immutable tree's explicit `dma-coherent`, `dma-noncoherent`, `iommus`, `iommu-map` and `iommu-map-mask` bindings. An enabled positive DMA device with neither a complete direct binding to an enabled IOMMU nor coverage from its nearest ancestor nexus, malformed phandles or cell sequences, duplicate phandles, a disabled target, a malformed or ambiguous nexus translation row, or insufficient observation scratch contradicts the declaration and refuses admission. Nexus maps are validated as whole evidence: fixed four-cell rows name input base, unit phandle, output base and nonzero length, input/output arithmetic stays inside the 32-bit binding space, rows are sorted in caller-owned scratch and must be disjoint, and every target is an enabled translation unit whose single specifier cell matches Tarwin's scalar row form, and the optional mask stays inside the architectural sixteen-bit PCI requester space. Only a union of rows covering the complete masked child-requester domain corroborates descendants; a partial nearer nexus is never bypassed in favour of an outer map. Trees with no positive DMA marker still rely on the authenticated declaration rather than inference from device names; exact evidence or refusal remains the rule.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Firmware-IOMMU tests build tables and damage their structure, checksums, mapping targets, generation and requester ranges. Behavioral coverage includes complete and incomplete PCI spaces, out-of-order mappings, contradictory witnesses, absent MCFG, direct-to-ITS mappings, SMMUv1/v2 destinations, RIMT's IOMMU-on-PCI exception, raw-nexus complete/partial coverage of child DMA masters, nearest-nexus precedence, one-cell target validation and malformed node arrays. Scale checks use large split mapping tables, reversed raw-device-tree nexus rows and byte-read counting to prove that unordered coverage, nexus-row sorting and RIMT target validation scale with the evidence rather than with repeated whole-table scans or pairwise row scans; indexed and sorted paths use exact caller-pinned scratch and no hidden allocation.
        """#)
    }
}
