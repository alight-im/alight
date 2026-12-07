import DocKit

/// DocKit conversion of `BO-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-071 — The PE32+ application exists for rv64 (tarboot/uefi/rv64), the same boot sequence as…", path: "tarwin/decisions/bo/bo-071-the-pe32-application-exists-for-rv64-tarboot-uefi-617810f5")
enum DecisionBO071ThePe32ApplicationExistsForRv64617810F5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The PE32+ application exists for rv64 (`tarboot/uefi/rv64`), the same boot sequence as the other two with four rv64 parts. (1) The image: no toolchain emits PE32+ for RISC-V, so the application is linked as a position-independent ELF at address 0, copied out flat, and fronted by a PE32+ header written in `Entry.S` (machine 0x5064, EFI application, sections `.text`, `.reloc` and `.data`, each whole pages). Its base relocation block is empty; the entry applies the image's `R_RISCV_RELATIVE` relocations itself before any other code and returns EFI_LOAD_ERROR on any other kind. (2) Section 5.1 evidence under ACPI: the hart inventory is the MADT's RINTC entries; each hart's ISA string and MMU type come from the RHCT hart info node carrying that hart's ACPI processor UID (`tableRV64ProcessorEvidence`), reduced to the same seven-word discovery snapshot the device-tree form gives (BO-068). The hart must be named by exactly one hart info node, which must reference exactly one ISA string node and exactly one MMU node, each offset the start of a node; anything else is no evidence. The ISA string is read by the unprivileged specification's naming rules (`rv64`, single letters with optional versions, `g`, `b`, underscore-separated names with an optional trailing version). `vlenb` is read by each hart: the others are started through SBI HSM at a probe that stores it and stops the hart again, and all must equal the boot hart's. The boot hart is the one `RISCV_EFI_BOOT_PROTOCOL` names, and SBI HSM must report it started and every other hart stopped. The application refuses unless it runs in HS-mode. (3) IOMMU coverage is read from RIMT (`rimtCoversAllDevices`), alongside DMAR, IVRS and IORT (BO-056), exactly one of the four present: at least one device node; every platform device node has an ID mapping and all its mappings lead to IOMMU nodes; every PCIe root complex node maps requester IDs 0 through 0xffff of its segment without a hole to IOMMU nodes, `Number of IDs` taken as a count, the one permitted omission being the requester ID of an IOMMU that is itself a PCIe function of that segment; every MCFG segment has a root complex node. (4) Entry state: after ExitBootServices tarboot turns interrupts off, points `stvec` at a stop, writes `satp` = 0 and flushes; the hold of the other harts is then asked of SBI HSM hart by hart, and `transferRV64MeasuredKernel` checks the state before the jump with `a0` = boot hart, `a1` = block. On QEMU 10.1 under its EDK II the application runs to TARWIN-B0004 at the first section 5.2 fact (no Secure Boot variable; that build has no TPM driver either); `tarboot/tests/RV64TransferProbe` runs parts (2) and (4) from the application's own sources on `virt` with four harts. QEMU's RIMT with `iommu-sys=on` maps 0xffff IDs from 0, leaving requester ID 0xffff outside the IOMMU, and is judged not to cover all devices.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 rule 1 asks for a PE32+ application per architecture; UEFI defines the RISC-V image as PE32+ with machine 0x5064, and a hand-written header over a flat position-independent image is how such images are produced where no COFF back end exists; applying relocations in the entry keeps the header's relocation data trivially correct. Section 5.1 says every CPU, and ACPI firmware describes harts only through RHCT, so the per-hart node is the evidence; requiring exactly one ISA and one MMU node removes any choice between conflicting descriptions. `vlenb` is in no table and threads migrate, so it is read on each hart. Section 5.2 makes the IOMMU mandatory for all DMA-capable devices: a requester ID no mapping covers is a device firmware has left untranslated, and an IOMMU does not translate its own function. Section 6.6 fixes `satp` = 0 and other harts stopped through SBI HSM; EDK II runs applications translated one to one, so dropping translation changes no address.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1758, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
