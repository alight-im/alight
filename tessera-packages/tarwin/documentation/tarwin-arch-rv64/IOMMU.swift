import DocKit

/// Conceptual contract for RISC-V IOMMU support in the rv64 architecture port.
///
/// This page records the ownership split between the architecture package,
/// memory management, device composition and interrupt routing. It is the
/// subsystem contract behind the implementation and behavioral tests.
@DocPage(title: "Tarwin rv64 IOMMU", path: "tarwin/arch/rv64/iommu")
enum TarwinArchRv64IOMMU {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin treats the RISC-V IOMMU as mandatory isolation machinery, not as a device-specific option. A DMA-capable device is never handed to a driver unless its device id is behind a device directory entry whose first-stage domain, optional second stage, interrupt remapping state and invalidation protocol have all been validated. Bare mode is boot or diagnostic evidence, never the production posture of an assigned device.
        """#)

        DocText(#"""
        The rv64 architecture package owns exact architectural facts: capability admission, register offsets, device-directory geometry, context doublewords, process-directory modes, circular-queue arithmetic, command encodings, MSI mask and pattern recognition, interrupt-file extraction and first-stage translation-table construction. It deliberately does not own firmware discovery, MMIO serialization, allocation policy, global device-slot ownership or interrupt-service routines. Those belong to platform and kernel composition, which uses these validated operations without bypassing them.
        """#)

        DocText("Isolation domains").docHeading(1).tocID("isolation-domains")

        DocText(#"""
        Every device slot has its own first-stage IOMMU domain. The translation builder accepts only pinned caller-owned table memory, allocates that memory as radix tables from front to back and refuses any device mapping that overlaps the table reservation. A device therefore cannot use its domain to rewrite the very evidence that constrains it. Insertions are atomic construction decisions: capacity, path shape, alignment, aperture and overlap are preflighted before a table link is made so refusal does not leave a half-built branch.
        """#)

        DocText(#"""
        IOMMU first-stage PTEs use the standard RISC-V page-table format rather than a private encoding. The architecture surface exposes the transaction permissions read, write, execute and user privilege, rejects write-without-read, keeps global clear so scoped invalidation is exact, and starts accessed set with dirty set for writable mappings because DMA access dirt is not Tarwin page-reclaim evidence and units without atomic A/D update must not fault the first transaction. Svpbmt is encoded only when the unit reports support and NAPOT contiguity remains separate from ordinary leaf construction. Sv48 is the baseline host-domain mode and Sv57 is admitted only as independent capability evidence.
        """#)

        DocText("Nested translation and PASID contexts").docHeading(1).tocID("nested-pasid")

        DocText(#"""
        Device contexts preserve the architecture's two-stage distinction. The first stage translates an IOVA to a guest physical or supervisor physical address as selected by composition; the second x4 stage translates guest physical addresses for assigned virtual machines. The root of an active x4 table is sixteen KiB in size and alignment because the architecture widens the top level by two bits. The GSCID names that second-stage cache scope; composition allocates it consistently for devices sharing one virtual-machine page table rather than relying on table identity coincidence.
        """#)

        DocText(#"""
        Process directories are the IOMMU form of shared virtual addressing. PD8, PD17 and PD20 are admitted only when the capabilities register implements them. When PDTV is clear, the context's first-stage pointer and PSCID are used directly; when PDTV is set, the process id selects a process context and the device-level PSCID is ignored. Default process id zero is legal only in process-directory mode. Reserved encodings, unsupported modes and inconsistent ATS/PRI/T2GPA feature dependencies fail closed before a device can consume them.
        """#)

        DocText("Interrupt remapping").docHeading(1).tocID("interrupt-remapping")

        DocText(#"""
        MSI isolation is part of DMA isolation. Tarwin uses the extended device context on an IOMMU with flat MSI page tables because MSI writes are memory writes and otherwise would be constrained only by ordinary address translation. The mask and pattern select guest physical pages that represent virtual interrupt files. Comparison is done on page numbers with mask bits wildcarded from both sides; the interrupt-file number is formed by parallel extraction of the masked page-number bits, exactly as the AIA flat MSI table lookup requires.
        """#)

        DocText(#"""
        The flat table implementation is dense and allocation-free. At most nine wildcard bits are admitted, matching Tarwin's 512-vCPU machine bound, and every index is produced directly by parallel bit extraction rather than by searching entries. The table root must be naturally aligned when the dense table exceeds one page because the architecture forms an entry address with a bitwise OR; insufficient alignment would let two interrupt-file numbers alias one entry. Table memory starts completely invalid, so firmware or previous-owner bytes cannot raise an interrupt before a vector owner publishes an entry.
        """#)

        DocText(#"""
        An edit is architecture-visible only as ordered writes followed by cache maintenance. Installation writes the MRIF information word before the valid PTE word. Replacement first clears validity, then writes the new information word and only then publishes the new valid PTE, so a concurrent IOMMU walk can see the complete old pair, the invalid transition or the complete new pair but never a torn mixture. The exact scoped invalidation is IOTINVAL.GVMA with both GV and AV set, the MSI write's guest page and the device context's GSCID; when the exact page is unknown the composition must pay the wider GSCID invalidation. Retirement is not vector-release permission until the invalidation has completed and an IOFENCE.C with write ordering has drained already processed MSI writes.
        """#)

        DocText(#"""
        A DMA device context cannot combine a flat MSI table with a Bare second-stage mode because the architecture itself requires `msiptp` Off there. This shapes host assignment as well as virtual-machine assignment: a production host slot keeps the driver's first-stage domain but also carries a Tarwin-controlled non-Bare x4 stage, so the first-stage product is a guest-physical MSI-file page that can be remapped before ordinary nested translation. The rv64 constructors refuse the contradictory Bare composition before the device directory is programmed. The architecture package does not choose interrupt identities or IMSIC file placement: device composition allocates a contiguous IMSIC identity run and supplies the exact interrupt-file address, while this surface proves the selected virtual interrupt-file page, entry payload, write order, invalidation scope and device-context words. A unit without flat MSI tables can still appear in capability evidence, but it does not admit Tarwin device assignment when assignment requires interrupt remapping.
        """#)

        DocText("Queues, faults and completion").docHeading(1).tocID("queues-faults")

        DocText(#"""
        Command, fault and page-request queues are circular memory rings with architectural entry counts of a power of two. Empty is head equal to tail; full is tail equal to head minus one, so one entry is always unusable. The ring implementation performs only arithmetic. Producers must write entries, order those writes for device visibility and publish the tail afterwards; consumers must process records before advancing head. A queue base register is accepted only when its full byte extent fits inside the unit's physical-address width.
        """#)

        DocText(#"""
        Fault records are evidence, not policy. The package validates the architectural field widths and preserves unknown transaction-type values instead of reclassifying them. The composition decides whether a fault tears down a slot, quarantines a device or reports a driver contract violation. Disable-translation-faults is represented exactly because it suppresses only the translation faults named by architecture; it never suppresses the memory-safety requirement to isolate the device.
        """#)

        DocText("Invalidation protocol").docHeading(1).tocID("invalidation-protocol")

        DocText(#"""
        Unmapping is not complete when a PTE is cleared. Tarwin must issue the scoped IOTINVAL command, invalidate device-directory or process-directory cache entries when those structures changed, use ATS invalidation for devices with an address translation cache and then wait for an IOFENCE.C whose completion covers every previously fetched command. The fence's PR and PW controls must match the reads and writes whose traffic is being ordered to the global ordering point. Only after that completion may backing frames be reused, reallocated or exposed to another owner.
        """#)

        DocText(#"""
        The invalidation constructors therefore reject ambiguous scope. When a valid bit is clear, the corresponding GSCID, PSCID, device id, process id or address operand must be zero. This is stricter than hardware decoding of ignored fields and intentionally so: a Tarwin producer must state whether it means global invalidation or a scoped invalidation instead of accidentally leaving stale cache entries behind because a nonzero operand was silently ignored.
        """#)

        DocText("Evidence rule").docHeading(1).tocID("evidence-rule")

        DocText(#"""
        Host behavioral tests cover exact capability admission, malformed reserved evidence, directory geometry, ring wrap and full behavior, invalidation and fence encodings, device-context capability dependencies, MSI matching, large-page alignment, high-aperture placement, PBMT refusal, overlap refusal, non-mutating failure and multi-branch scale. Hardware-ordering composition remains probe work: a probe must prove the actual MMIO publication order, command completion and fault delivery before the platform composition is considered conforming.
        """#)
    }
}
