import DocKit

/// DocKit conversion of `BO-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-069 — The PE32+ application exists for x64 (tarboot/uefi/x64), the same boot sequence as…", path: "tarwin/decisions/bo/bo-069-the-pe32-application-exists-for-x64-tarboot-uefi-3c1ad0ab")
enum DecisionBO069ThePe32ApplicationExistsForX643C1AD0AB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The PE32+ application exists for x64 (`tarboot/uefi/x64`), the same boot sequence as aarch64 with four x64 parts. (1) Section 5.1 evidence is read on every processor: the boot processor reads its own CPUID leaves and VMX capability registers, and firmware's multiprocessor services (`EFI_MP_SERVICES_PROTOCOL`, `StartupThisAP`) run the same read on each other processor, which also reports its APIC ID; the ID has to be that of one MADT processor not yet seen, and a machine whose firmware has no such service, or has a disabled or unhealthy processor, is refused. (2) "Application processors not started" is made true, not assumed: after ExitBootServices tarboot puts its local APIC in x2APIC mode and sends an INIT to every other processor in the MADT, which leaves each waiting for a start-up IPI; that is the evidence `admitX64ApplicationProcessorHold` takes. (3) The identity map is tarboot's own: four levels, 2 MiB leaves, present and writable, covering address 0 to the highest end of any memory or firmware-data region of the final memory map, in loader pages below 4 GiB reserved before ExitBootServices. Firmware's map is not kept. (4) The switch to it always goes the same way, through a routine copied to a loader page below 4 GiB: 64-bit to a 32-bit segment of tarboot's own descriptor table, paging off, CR4.LA57 off, CR3 loaded, paging on, back to 64-bit. CR4.CET and CR4.PCIDE are cleared first. The kernel is entered by a jump with interrupts off and `rdi` holding the block's address, after `transferX64MeasuredKernel` has walked the tables in memory. On QEMU the application runs to the CPU refusal (TARWIN-B0004, no CET); `tarboot/tests/X64TransferProbe` runs the parts after admission, from the application's own sources, on `q35` with several processors and from five-level paging, and checks the result against QEMU's view of each processor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 asks for an identity map of the loaded images and the block, with the application processors not started; it does not say whose tables or how the other processors got to that state. UEFI leaves them halted inside firmware code that ExitBootServices gives away, so "not started" has to be produced, and INIT is the architectural way to put a processor back to the state a start-up IPI expects. Firmware's tables may be five-level, may map memory read-only or non-executable where the kernel is installed, and live in memory the kernel will reclaim; tables tarboot built are four-level, exact and in memory the boot information block names as loader memory. Paging depth changes only with paging off, which needs code and tables below 4 GiB, and EDK II loads the image above 4 GiB when memory allows, hence the copied routine; using that one path whether or not firmware ran five-level means the path QEMU exercises is the path every machine takes. CPUID is per processor and a firmware table says nothing about features, so only running the read on each processor satisfies "every CPU"; the multiprocessor service is the one firmware interface that does so before ExitBootServices, while the result can still be printed and refused with a status. 1 GiB leaves would need fewer tables but are not in the mandatory column. No emulator offers a CPU with CET, IBT and the rest of the x64.v3 column, so the refusal is what QEMU can show of the application, and the probe keeps the code after it from being unexercised.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1756, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
