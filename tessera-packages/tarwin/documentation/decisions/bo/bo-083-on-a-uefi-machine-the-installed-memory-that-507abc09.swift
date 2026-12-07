import DocKit

/// DocKit conversion of `BO-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-083 — On a UEFI machine the installed memory that section 5.2 is checked against is what…", path: "tarwin/decisions/bo/bo-083-on-a-uefi-machine-the-installed-memory-that-507abc09")
enum DecisionBO083OnAUefiMachineTheInstalled507ABC09 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a UEFI machine the installed memory that section 5.2 is checked against is what firmware's SMBIOS memory devices state, and never less than the memory the firmware memory map describes (`firmwareInstalledMemoryBytes`, `tarboot/Sources/Tarboot/FirmwareMemoryDevices.swift`). `tarboot` takes the SMBIOS entry point from the configuration table, the 64-bit one (`_SM3_`) before the 32-bit one (`_SM_`), checks its checksums, and reads the structure table only where the whole of it lies in one readable region of the map. It adds the size of every memory device (type 17): the 16-bit size in megabytes or kilobytes, the extended size where the 16-bit one says so; an empty socket and an unknown size add nothing, a logical non-volatile device (memory type 0x1f) adds nothing, and a part whose technology is NVDIMM-F, NVDIMM-P or Intel Optane persistent memory adds only the volatile size it states. A table that is absent, damaged (a structure running off its end, strings without their terminator) or without a memory device states nothing, and the map's count stands alone: the sum of its descriptors that are memory, as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires "at least 16 GiB" of memory and does not say how a boot loader counts it. The map describes the memory firmware hands out, and what firmware keeps to itself (a framebuffer, a management engine's share, memory stolen for integrated graphics) is `EfiReservedMemoryType`, the same type as reserved address space that is no memory at all, so it cannot be counted from the map: a machine sold with exactly 16 GiB was refused with `TARWIN-B0004` as soon as its firmware drove a display from RAM (QEMU's `ramfb` under EDK II takes 8 MiB so). SMBIOS memory devices are the firmware's statement of what is installed. Taking the larger of the two keeps a machine whose firmware publishes no usable SMBIOS, or whose memory devices understate (hot-added or virtual memory), admitted exactly as it was; the check is an admission of hardware, not a security boundary, and firmware that lies about memory is Secure Boot's to exclude. Persistent memory is not counted because the kernel cannot use it as memory (the map's own count leaves `EfiPersistentMemory` out for the same reason).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1770, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
