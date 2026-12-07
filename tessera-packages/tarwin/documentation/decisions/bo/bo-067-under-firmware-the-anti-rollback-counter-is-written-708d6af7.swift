import DocKit

/// DocKit conversion of `BO-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-067 — Under firmware the anti-rollback counter is written by its own NV index, not by the platform hierarchy.", path: "tarwin/decisions/bo/bo-067-under-firmware-the-anti-rollback-counter-is-written-708d6af7")
enum DecisionBO067UnderFirmwareTheAntiRollbackCounter708D6AF7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Under firmware the anti-rollback counter is written by its own NV index, not by the platform hierarchy. On a UEFI machine NV index `0x01505402` is platform-created with AUTHWRITE, an empty authValue and WRITE_STCLEAR (`TPMCounterWriter.indexUntilLocked`, Name from `firmwareSecurityFloorNVName`); the UEFI application raises it for a confirmed slot with the index password and then issues TPM2_NV_WriteLock, checked by reading the index back as write-locked, before it measures anything, whichever set boots, and refuses to boot if the lock cannot be proven. It also locks the counter before handing back to firmware. The raw payload keeps the PPWRITE index of BO-054 (`.platformHierarchy`). The recovery set of a UEFI machine is read from a volume other than the one tarboot started from; `tarboot/uefi/qemu/slots.sh` runs the section 6.5 scenarios of the raw payload's `slots.sh` on that path, with the recovery set on a second disk.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.5 names a TPM NV counter but not who may write it. Firmware that follows the TCG PC Client Platform Firmware Profile replaces the platform authorization with a random value, or disables the hierarchy, before it starts a boot loader (EDK II does), so a PPWRITE counter can never be raised by a UEFI application: the first confirmed boot of a newer set stopped with the counter unchanged on QEMU. An index-written counter that is locked until the next TPM restart gives the same property PPWRITE gave the payload: only the loader of each boot can raise it, and nothing can lower or redefine a platform-created counter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1754, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
