import DocKit

/// DocKit conversion of `VM-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-039 — A Linux x86-64 kernel is entered directly through the 64-bit boot protocol…", path: "tarwin/decisions/vm/vm-039-a-linux-x86-64-kernel-is-entered-directly-750d8928")
enum DecisionVM039ALinuxX8664KernelIs750D8928 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Linux x86-64 kernel is entered directly through the 64-bit boot protocol (`tvmm/Sources/TVMM/LinuxBoot.swift`): boot protocol 2.12 or later with a 64-bit entry and a page-aligned preferred address is required; the protected-mode kernel is loaded at its preferred address and entered 0x200 past it with the boot parameters' address in RSI, on the VM-035 identity tables. The initrd is placed as high as RAM and the image's own limit allow and must lie above the kernel's initialization area. The boot parameters carry the ACPI root pointer and a memory map in which low memory and RAM above 1 MiB are usable, the firmware-table window is ACPI data, and every machine window passed as reserved is reserved. Images or layouts that do not fit are refused before anything is written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Direct kernel entry is the development path of §24.1 ("direct kernel boot for development"); it does not replace UEFI boot for other operating systems. Handing the root pointer through the boot parameters avoids a legacy BIOS-area scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1904, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
