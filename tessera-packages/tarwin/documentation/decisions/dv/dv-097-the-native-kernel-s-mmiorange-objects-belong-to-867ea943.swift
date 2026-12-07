import DocKit

/// DocKit conversion of `DV-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-097 — The native kernel's MmioRange objects belong to the slot object that publishes them…", path: "tarwin/decisions/dv/dv-097-the-native-kernel-s-mmiorange-objects-belong-to-867ea943")
enum DecisionDV097TheNativeKernelSMmiorangeObjects867EA943 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `MmioRange` objects belong to the slot object that publishes them (`KernelDeviceSpace`, `tarwin-device/kernel`), and `KernelDeviceContext` conforms to `MmioCallContext`, so `DeviceSlot.mmioRanges` and `MmioRange.map` run on the kernel call context. (1) A slot object carries one `MmioRange` object per register region the registry enumerated for its device, at most sixteen, in a slab parallel to the slot pool; a range is found from its header address by arithmetic and holds no geometry of its own: every map reads the aperture from the registry under the device lock, so a range can never describe memory the registry no longer gives the device. The objects are made with the slot, before the group is assigned, and a slot whose ranges cannot be named is not created. (2) The space holds one reference to each range while the lease is live and drops it when the lease's revocation completes. A range handle a driver still holds then names an object that answers `DeviceLost` to every use and reaches no hardware; a slot's storage is not returned to the pool while one of its range objects is alive, so a stale handle can never come to name a later slot's region. (3) `mmioRanges` installs the handles under the caller's table lock and the device lock and writes the names to the caller's array after both are released, because a user copy may fault and be resolved by sleeping; when the copy fails the names are closed again and the call fails with `InvalidArgument`, so the listing stays all-or-nothing. (4) `map` checks the lease, the aperture bounds and the cache rule and calls the composition's `DeviceCallMachine.mapRegisters` under the device lock. Group revocation takes the same lock, so a mapping is either made before `revokeMaps` and removed by it or refused with `DeviceLost`; `mapRegisters` therefore may not sleep. The address space stays behind that function: it maps the span non-executable with the architecture's device attributes into the calling process only and records it against the lease. (5) To make this possible without the hosted process model, `SlotMmioRangesQuery` and `SlotMmioMapQuery` gained entry points that take the caller's handle table and identity directly, and `SlotMmioInventory` holds its ranges inline instead of in an array; the hosted entry points are wrappers over them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 19.2, 19.3, 5.4; DV-096
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2407, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
