import DocKit

/// DocKit conversion of `DV-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-101 — KernelDeviceContext conforms to DoorbellCallContext, so MmioRange.grantDoorbell runs on…", path: "tarwin/decisions/dv/dv-101-kerneldevicecontext-conforms-to-doorbellcallcontext-so-a0d5f7f6")
enum DecisionDV101KerneldevicecontextConformsToDoorbellcallcontextSoA0D5F7F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelDeviceContext` conforms to `DoorbellCallContext`, so `MmioRange.grantDoorbell` runs on the native kernel, and the grants belong to `KernelDeviceSpace`. The composition supplies `DeviceDoorbellHardware` (`DeviceCallMachine.doorbells()`): whether a page of a node's register region is one its driver designated (GP-004), the write-only, uncached, never-executable mapping into the client, which it refuses when the platform cannot enforce it (GP-044), and its removal; a machine without one has `NoDeviceDoorbells` and grants nothing. (1) The space keeps a fixed run of grant records per slot object (`doorbellsPerSlot`, from the storage it is built with); a grant beyond it is `Exhausted`, and a space built without the storage answers `Unsupported`. A record holds a reference on the client's process object until the mapping is gone. (2) The checks, the mapping and the record are made under the device lock, so a grant is either recorded before the group's revocation and removed by it, or refused. A page has one client until the lease ends; a second grant of it is `Busy`, also after its client has exited. (3) Revoking the slot removes its doorbell mappings in the registry's `revokeMaps` step, with the driver's own register mappings and before the group is quiesced and reset; a mapping that cannot be removed keeps the group from being reset or reassigned and is tried again. Client references are given back after the device lock is released. (4) For a device that left the machine the mappings are removed when its slot object is revoked (the driver closes it or exits), as for its DMA mappings; nothing more is granted on it meanwhile. (5) Both handles are pinned before the device lock is taken, so a bad process name is reported before an undesignated or busy page, where the portable `DoorbellMappings` reports the page first. (6) `settle` gained an overload that takes the doorbell hardware and a `dispose` for a client whose last reference was a grant's; the older overloads use `NoDeviceDoorbells`, whose `unmap` answers false, so a space with grants that is settled without its hardware never frees a group whose client mapping may remain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.3 has the kernel check the page and record the grant so that it is revoked with the driver's slot, without saying where the record lives, how many a slot may have, or in which teardown step the client mapping goes. Removing it with the CPU mappings is the order `DoorbellMappings.revoke` already documents. Finding a page's record scans the slot's own run, which `doorbellsPerSlot` bounds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2411, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
