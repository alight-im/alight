import DocKit

/// DocKit conversion of `DV-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-099 — The native kernel's Interrupt objects belong to KernelDeviceSpace, and…", path: "tarwin/decisions/dv/dv-099-the-native-kernel-s-interrupt-objects-belong-to-05c7ea56")
enum DecisionDV099TheNativeKernelSInterruptObjects05C7EA56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `Interrupt` objects belong to `KernelDeviceSpace`, and `KernelDeviceContext` conforms to `InterruptsCallContext` and `InterruptCallContext`. (1) Delivery is through the object's signal word: the kernel's handler acknowledges and masks the source, raises `signaled` on the `Interrupt` object and wakes its observers; the driver binds the interrupt to its port with `Object.waitAsync` (or waits on it), which is why an interrupt handle now carries Wait beside Manage and Signal. This amends DV-015's "only Manage and Signal"; the handle stays neither duplicable nor transferable. No separate bind call exists in the ABI, and §18.2 rule 1's port completion is the wait-async packet. (2) `Interrupt.complete` clears `signaled` and unmasks. It answers 23 when nothing was delivered since the last completion, `DeviceLost` once the lease ended and `AccessDenied` to a process that is not the slot's driver. (3) Each slot has a fixed run of interrupt objects (`interruptsPerSlot`, from the storage the composition gives the new initializer): the device's wired interrupts first, created with the slot, then vectors, allocated in order and not reused until the lease ends. A device with more wired interrupts than a run holds gets no slot (`OutOfMemory`); a space built without interrupt storage answers both calls `Unsupported`. (4) One call names at most 64 interrupts (`interruptNamesPerCall`), because the names are staged on the kernel stack; a driver wanting more vectors calls again. (5) A source is masked until its handle exists: wired interrupts are unmasked in the lock hold that installs their handles, vectors after the names reached the caller's array. A failed copy closes the names and gives the vectors back. (6) The interrupt path takes no lock: one atomic state per interrupt (idle, armed, delivered, revoked) decides whether a delivery is taken, and the route the composition's `DeviceInterruptHardware` is given is the object's index, so finding the object is arithmetic. (7) Revocation relies on `GroupTeardown.maskInterrupts` to mask every source of the group, free its vectors and remapping entries and return only when no handler runs; `settle` then marks every interrupt of the lease revoked, raises `error` on it and wakes its observers. Slot storage is not reused while any interrupt handle of the old lease is open.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §18.2 rule 1 says the kernel posts a completion to the port the driver bound the interrupt to, and §19.2 lists `interrupts`, `allocateVectors` and `Interrupt.complete`, but no call binds an interrupt to a port. The alternative, a kernel-private binding made at slot creation, would need a port argument on the slot's creation and a second delivery mechanism beside object signals. A lock in the interrupt path would have to mask interrupts around every device call. Evidence: `kernel/Tests/TarwinDeviceKernelTests/InterruptTests.swift`: masking from delivery to completion, one completion per delivery, whole-or-nothing vector allocation, failed copies, revocation, storage reuse, and a benchmark at 16 and 2,000 assigned devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2409, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
