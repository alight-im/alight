import DocKit

/// DocKit conversion of `BO-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-066 — The UEFI application is proven on QEMU by tarboot/uefi/qemu/boot.sh: EDK II on virt at…", path: "tarwin/decisions/bo/bo-066-the-uefi-application-is-proven-on-qemu-by-c4b5df57")
enum DecisionBO066TheUefiApplicationIsProvenOnC4B5DF57 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The UEFI application is proven on QEMU by `tarboot/uefi/qemu/boot.sh`: EDK II on `virt` at EL2 with Secure Boot enforcing starts a platform stand-in (`uefi/qemu/platform`, QEMU only, not part of tarboot), which raises the two versions firmware reports to UEFI 2.10 and ACPI 6.5 (system-table CRC and FADT checksum kept valid) and has firmware's own `LoadImage` start `\EFI\TARWIN\TARBOOT.EFI`, so Secure Boot still decides whether tarboot runs. The machine carries one PCIe root port that reserves every remaining bus number (`bus-reserve=254`), so QEMU's IORT maps all requester IDs of the root complex to the SMMUv3 and none to the ITS directly. tarboot itself is unchanged and unaware of the stand-in. The boot-path test kernel finds its console from the device tree when handed one and from ACPI's SPCR otherwise. The run passes when two boots end in the kernel's `BOOT-TEST PASS` at different placements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §36.2 W0 asks for tarboot booting on QEMU aarch64, and section 6.2 makes the PE32+ application the UEFI form; every EDK II build available for `virt` reports UEFI 2.70 and an ACPI 6.3 FADT, which section 5.2 refuses (TARWIN-B0004), so nothing after platform admission had run under firmware. Relaxing the check in tarboot, or a debug switch that skips it, would put a bypass into the production loader; a separate program that plays the compliant firmware keeps the loader byte-for-byte the production one and confines the pretence to the harness. The IOMMU answer is not pretended: without the root port QEMU sends the requester IDs of absent buses straight to the ITS, which BO-056 rightly counts as uncovered because a bridge hot-plugged there would bypass translation; reserving the buses makes the machine actually covered.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1753, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
