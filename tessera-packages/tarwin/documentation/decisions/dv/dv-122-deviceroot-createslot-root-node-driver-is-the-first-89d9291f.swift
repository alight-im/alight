import DocKit

/// DocKit conversion of `DV-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-122 — DeviceRoot.createSlot(root, node, driver) is the first DeviceRoot system call, in its…", path: "tarwin/decisions/dv/dv-122-deviceroot-createslot-root-node-driver-is-the-first-89d9291f")
enum DecisionDV122DevicerootCreateslotRootNodeDriverIs89D9291F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceRoot.createSlot(root, node, driver)` is the first DeviceRoot system call, in its own private bank at `0x10a00` so every already-assigned private call number remains unchanged. `root` is the caller's Resource handle that authorizes the kernel-registered DeviceRoot, `node` the hardware registry's boot-local node identifier, and `driver` a caller-held Process handle with Manage. Success installs the new DeviceSlot handle in the caller's table and answers it in `first`; all ownership, group isolation, node assignability, pool capacity and reuse rules are exactly those of the pre-existing `KernelDeviceContext.createSlot` mechanism.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §9.4 makes DeviceRoot a kernel resource and §19.1–2 require the DeviceKit manager to turn registry nodes into per-node driver authority, while DeviceKit.md's launch path needs that slot as the root device argument, but neither section specifies a call number or register shape. Three register words are enough because every operand is already a kernel object name or registry scalar. Creating the handle in the caller's table matches the rest of the kernel object-creator calls and lets the manager transfer it to the driver through ordinary channel authority; this adds no second transfer mechanism. A separate bank keeps this addition from renumbering existing private DeviceKit and platform calls while open question 14's broader DeviceRoot enumeration/grant surface is implemented. `DeviceSpaceTests.testDeviceRootCreateSlotCallUsesTheKernelAuthorityPath` exercises the dispatched call and its failure path, and `NativeDeviceAccessTests.testDeviceRootCreateSlotCarriesRootNodeAndDriver` proves LibTessera-facing wire order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2714, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
