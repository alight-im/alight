import DocKit

/// DocKit conversion of `VM-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-045 — A Tessera guest on the KVM host backend is entered by tvmm in tarboot's place (tvmm run…", path: "tarwin/decisions/vm/vm-045-a-tessera-guest-on-the-kvm-host-backend-169922a0")
enum DecisionVM045ATesseraGuestOnTheKvm169922A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Tessera guest on the KVM host backend is entered by tvmm in tarboot's place (`tvmm run --kernel <kernel image> --boot-set <archive>`, `tvmm/Sources/TVMMLinux/TarwinGuest.swift`, `tvmm/Sources/TVMMTarwin/TarwinKernel.swift`). The kernel image is inspected, placed and relocated by tarboot's own loader (`Tarboot.inspectUnsignedELF`, `installKernelImage`) at a virtual position of `TarwinImage.kernelImagePosition` and a page-aligned physical base, each chosen by its own word from the host's generator, separate from the 64-byte TBIB seed. Guest memory is laid out as: ACPI tables at 0xE0000 (128 KiB), the handoff block and its memory-map page at 1 MiB, 64 pages of entry tables, the boot set, then the kernel at a drawn page among those that keep it inside RAM. `TvmmDirectBootInstaller` takes the firmware-table form (`TvmmBootFirmwareTables`): for ACPI (x64 only) it requires a revision-2 root pointer with both checksums whose XSDT lies in the extent, publishes it in the block's RSDP field with no device tree, and names the extent ACPI-reclaimable (kind 4) in the memory map. The entry state is §6.6 plus what UEFI leaves for an image it starts: CR4.OSFXSR and OSXMMEXCPT set, CR0.EM clear. Neither the kernel image's signature nor the boot set is verified by tvmm on this path; it accepts the unsigned image form, and the boot-set bytes are the caller's. The machine is `HostMachine` (`tvmm/Sources/TVMMLinux/HostMachine.swift`), the one a Linux guest gets; `HostMachineControl` lets an embedder read guest memory and stop the machine from outside its vCPU threads.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.2 says a Tessera guest boots through the Tarwin boot protocol but not who places the kernel when no tarboot runs in the guest, and §6.6 does not state the x64 floating-point control bits. Reusing tarboot's loader keeps one definition of placement and relocation; the kernel's first instructions use SSE exactly as they do after UEFI and tarboot, so the entry matches that state. Verification is left out rather than imitated because tvmm has neither tarboot's trust anchor nor a signed image on this path; it is a gap, recorded in the audit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1910, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
