import DocKit

/// DocKit conversion of `BO-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-058 — On UEFI systems the section 5.2 boot storage facts come from the device tarboot was…", path: "tarwin/decisions/bo/bo-058-on-uefi-systems-the-section-5-2-boot-c352f082")
enum DecisionBO058OnUefiSystemsTheSection5C352F082 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On UEFI systems the section 5.2 boot storage facts come from the device tarboot was loaded from (`tarboot/Sources/Tarboot/FirmwareStorage.swift`): the handle on the loaded image's device path that speaks EFI_NVM_EXPRESS_PASS_THRU_PROTOCOL is asked Identify Controller (version from VER; zero is no version) and Identify Namespace for the namespace node that follows it (capacity is NSZE blocks of the formatted LBA size). An image not loaded from an NVMe namespace has no storage facts and the machine is refused; UFS boot storage on UEFI is not yet read. Certificate validity and revocation are checked at the firmware real-time clock's UTC, but never earlier than the first second of the month of the train the application was built for.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec states the storage requirement but not how a loader learns it; asking the controller is the only source that is not a firmware declaration, and the boot device is the one whose driver the boot set must carry. The firmware clock is the only clock before the kernel runs and it can be set back; the train bound is fixed by the signed image, so a rolled-back clock cannot revive a signer that expired before this train shipped.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1745, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
