import DocKit

/// DocKit conversion of `DV-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-096 — The native kernel's DeviceSlot objects are owned by TarwinDeviceKernel…", path: "tarwin/decisions/dv/dv-096-the-native-kernel-s-deviceslot-objects-are-owned-b65761dd")
enum DecisionDV096TheNativeKernelSDeviceslotObjectsB65761DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `DeviceSlot` objects are owned by `TarwinDeviceKernel` (`tarwin-device/kernel`), a package of its own because the call context it joins is above tarwin-device. `KernelDeviceSpace` holds the registry, its lock (the one lock under which enumeration, hot-plug, assignment and every slot operation run) and a fixed pool of slot objects in boot-supplied storage, found by header-address arithmetic and a koid chained index as IP-057 pools channels. (1) A `DeviceSlot` object is one registry group lease: the object exists exactly as long as the lease is assigned or being torn down. (2) A slot is created by `KernelDeviceContext.createSlot(root:node:driver:)`: `root` names the caller's `DeviceRoot` resource, whose authority is its registered singleton identity and no right bit (a handle to any other resource is `AccessDenied`); `driver` names the driver's Process with `MANAGE`. The lease names that process, so the slot's operations answer only threads of that process, also while the manager still holds the handle; the manager then transfers it. (3) A slot handle carries `TRANSFER`, `READ`, `MANAGE` and `INSPECT` and never `DUPLICATE`, so one group has one holder. (4) Creation answers `Unsupported` for a node in no IOMMU group, `NotFound` for an unknown node, `Busy` while the group is assigned, still being torn down, cannot be isolated or the machine is being reconciled, and `OutOfMemory` when no slot object or handle is free (after one settle and two epoch turns). (5) Closing the last handle, and destruction, only queue the object; `settle` then runs the registry's revocation in the section 19.2 order (interrupts masked, mappings removed, DMA quiesced, device reset) through the composition's `GroupTeardown`, and a step that cannot finish (in-flight DMA, a staged reconciliation) leaves the object queued and the group unassignable; one `settle` call tries each waiting object at most once. A lease the registry no longer holds (the device left the machine and hot-unplug tore the group down) is not revoked again. The slot object's storage is reused only after the object space's read epoch. (6) Every slot call settles before and after it, so a close in the same process is complete when the close returns unless a step is still pending; a kernel also calls `settle` and `reclaim` from its timer tick. (7) A slot operation on a device that left the machine, or on a frozen registry, answers `DeviceLost` and touches no hardware. (8) Power and reset controllers are stored in the slot object and visited under the registry lock, which makes them one serialized sequence per slot; a device whose inventory lists no D0 has no power controller and `setPowerState` answers `Unsupported`. No system call number creates a slot yet (open question 14 of the audit); `createSlot` is the context operation that call will reach.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.2 gives a slot to "one driver" and orders its revocation but does not say where slot objects live, which process a slot answers, what rights its handle has, how a manager holding `DeviceRoot` names the driver, or what creation answers for each refusal. Binding the lease to the driver's process at creation is the only choice under which the existing providers' owner check (the calling process against the lease) holds with no window in which the manager could operate the device; a non-duplicable handle makes "one driver" a property of the handle table rather than a convention. Running teardown in `settle` keeps the handle-close path free of the registry lock and of hardware waits, as IP-057 does for channels, and leaving an unfinished group queued is the quarantine section 19.4 requires while DMA is in flight.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2406, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
