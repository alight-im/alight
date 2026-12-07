import DocKit

/// DocKit conversion of `DV-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-100 — KernelDeviceContext conforms to FirmwareCallContext, so DeviceSlot.firmwareCall runs on the native kernel.", path: "tarwin/decisions/dv/dv-100-kerneldevicecontext-conforms-to-firmwarecallcontext-so-7f88f257")
enum DecisionDV100KerneldevicecontextConformsToFirmwarecallcontextSo7F88F257 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelDeviceContext` conforms to `FirmwareCallContext`, so `DeviceSlot.firmwareCall` runs on the native kernel. The composition supplies `DeviceFirmwareHardware` (`DeviceCallMachine.firmware()`): the service table trusted enumeration bound to a node, and a bounded invocation of one entry; a machine without one has `NoDeviceFirmware`, whose devices have no services. (1) The call is admitted under the device lock (the caller is the lease's driver, the lease is live, the service index and both word counts match the table entry), the lock is released, the input words are copied from the caller, and the call is admitted again under the lock; firmware is invoked under that same hold, and the answer is copied to the caller after release. No user copy runs under a lock, and a slot revoked, unplugged or put into reset while the input was copied never reaches firmware. (2) Firmware runs under the device lock, like the configuration, power and reset controls, so a group's revocation or a device's removal waits for an invocation in progress and firmware never acts for a lease that has ended. (3) A call while the kernel is carrying out a reset or a power transition of the slot is `Busy`. (4) If the answer cannot be written to the caller the call fails with `InvalidArgument` although the service has acted once; the kernel does not undo or repeat it. (5) `SlotFirmwareCallQuery` exposes its steps (`pin`, `wellFormed`, `admit`, `settle`, `finish`) and `issue` is written over them, so the portable provider and the kernel context apply one error precedence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.2 lists `firmwareCall` among the slot's operations and DV-087 fixes its arguments and errors, but neither says how the call meets the device lock and the caller's memory. Holding the lock across the invocation serializes firmware calls of all devices, which matches ACPI's single interpreter lock; a composition whose firmware transport may wait for long must bound it and answer `uncertain`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2410, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
