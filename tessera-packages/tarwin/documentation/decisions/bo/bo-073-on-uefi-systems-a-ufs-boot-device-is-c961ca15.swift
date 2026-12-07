import DocKit

/// DocKit conversion of `BO-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-073 — On UEFI systems a UFS boot device is read through its host controller, superseding…", path: "tarwin/decisions/bo/bo-073-on-uefi-systems-a-ufs-boot-device-is-c961ca15")
enum DecisionBO073OnUefiSystemsAUfsBootC961CA15 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On UEFI systems a UFS boot device is read through its host controller, superseding BO-058's "UFS boot storage on UEFI is not yet read". When the loaded image's device path does not run through an NVM Express controller to a namespace, `firmwareBootStorage` (`tarboot/Sources/Tarboot/FirmwareStorage.swift`) finds the deepest handle on the path that speaks EFI_UFS_DEVICE_CONFIG_PROTOCOL; what remains of the path has to start at a UFS node (messaging, subtype 25) naming an ordinary logical unit, since a well-known unit (bit 7) holds no file system. `RwUfsDescriptor` then reads the Device descriptor (IDN 0) for wSpecVersion, two binary-coded-decimal digits of major and one of minor, and the Geometry descriptor (IDN 7) for qTotalRawDeviceCapacity in 512-byte units. A descriptor of another type, one the device cut short of the field, a zero version, a digit past nine, or a zero or unrepresentable capacity is no storage fact, and the machine is refused as before. The capacity is the device's, not the logical unit's the image came from.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 names UFS 4.0 beside NVMe 1.4 and BO-058 left a UEFI machine with UFS storage refused whatever it had. The UFS host controller's configuration protocol is the UEFI-specified way to query a device descriptor, and like Identify it is the device's own answer, not a firmware declaration. Section 5.2's 256 GB is a property of the storage device; a UFS device is routinely provisioned into several logical units with the EFI system partition in a small one, so the unit's size would refuse compliant hardware, whereas an NVMe drive almost always has one namespace (BO-058 keeps the namespace's size). Not run under firmware: neither EDK II build QEMU ships (ArmVirtQemu, OVMF) binds QEMU's `ufs` device, so the reductions are tested on the host and the firmware calls are compiled for all three architectures only.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1760, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
