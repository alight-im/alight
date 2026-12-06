import DocKit

/// Conceptual driver-contract documentation for zoned block storage.
///
/// This page explains how the Tarwin block wire's whole-zone operations meet
/// the NVMe Zoned Namespace command set, which firmware evidence is trusted,
/// and why malformed or incompatible zoned media fails at binding rather
/// than becoming a conventional block device.
@DocPage(title: "Zoned storage drivers", path: "tarwin/drivers/zoned-storage")
enum ZonedStorageDrivers {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's block layer exposes zoned media as zoned media. It does not emulate random writes on sequential-write-required zones, hide a zone boundary inside a larger write, or downgrade a zone-management operation to a flush or discard. A driver for a zoned device therefore has two duties: publish exact zone geometry in its block limits, and translate the wire's explicit zone actions into the device command set without widening their scope.
        """#)

        DocText("The wire contract").docHeading(1).tocID("wire-contract")

        DocText(#"""
        `BlockLimits.zoneBlocks` is zero for ordinary random-write media and nonzero for zoned media. Once it is nonzero, write-like operations may fill part of one zone but may never cross a zone boundary. Reads are outside the write-pointer machine and may cross boundaries. A `.zone` request names exactly one whole zone: its LBA is the zone start and its block count is the zone length, with the final zone allowed to be short when media capacity is not an exact multiple of the zone size.
        """#)

        DocText(#"""
        The action is semantic, not a raw device opcode. `open`, `close`, `finish` and `reset` describe the zoned-storage state transition required by the block layer. The driver owns the translation into the hardware encoding and must reject rather than pass through any future or malformed upper-layer value. Zone actions carry no DMA vector list and no data bytes; a driver implementation must not inspect vector grants for them.
        """#)

        DocText("NVMe discovery").docHeading(1).tocID("nvme-discovery")

        DocText(#"""
        The NVMe driver never infers zoned behavior from a vendor-specific byte, a nonzero field that merely resembles a zone size, or the presence of zone commands in a command-effects log. The namespace identification descriptor list is the command-set evidence. A namespace reporting command-set index 2 is zoned; a namespace reporting the NVM command set is ordinary; another command set is not interchangeable media and is refused at binding. When the controller advertises command-set-indexed I/O namespaces, absence of the namespace's command-set descriptor is contradictory firmware evidence, not a fallback to NVM.
        """#)

        DocText(#"""
        Namespace identification descriptors are byte-packed records. Implementations must parse their type and length without assuming four-byte alignment: a one-byte command-set descriptor leaves the next descriptor at an unaligned byte position. Reserved header bytes, duplicate command-set descriptors, wrong descriptor lengths and truncated records are malformed firmware evidence. Parsing is bounded by the single 4 KiB Identify page.
        """#)

        DocText(#"""
        Zoned geometry comes only from the command-set-specific ZNS Identify Namespace answer for the selected LBA format. The zone size is a direct count of logical blocks, not the zero-based encoding used by many other NVMe limits. It must be nonzero, no larger than the namespace and a power of two. A driver binds only geometry it can represent exactly in `BlockLimits`; it never rounds a zone size to make the media fit.
        """#)

        DocText("NVMe command translation").docHeading(1).tocID("nvme-translation")

        DocText(#"""
        Tarwin's whole-zone operations map to NVMe Zone Management Send as exact single-zone commands. The zone's starting LBA occupies the command's SLBA fields and the zone-send action occupies dword 13. The Select All flag remains clear because the wire operation names one zone. This matters even for reset: a malformed or confused upper-layer range must never become a broadcast reset of every zone on the namespace.
        """#)

        DocText(#"""
        The action mapping is owned by the driver: close is NVMe action 1, finish 2, open 3 and reset 4. The driver validates the complete block-wire shape before writing a submission entry. Refusal is write-nothing: no vector read, no doorbell, no partial submission entry and no reuse of a private PRP or dataset-management page, because zone management has no data payload.
        """#)

        DocText("Failure boundaries").docHeading(1).tocID("failure-boundaries")

        DocText(#"""
        Zone operation characteristics outside the driver contract are binding refusals. They are not capabilities the block layer can ignore safely: firmware is describing required zone-state behavior that the current wire does not expose. Refusing the namespace is narrower and safer than publishing incorrect zoned geometry or silently treating it as conventional media.
        """#)

        DocText(#"""
        Completion, timeout and reset ownership do not change for zoned commands. A validated completion is keyed by command identifier and queue; malformed completion evidence poisons the device epoch; a timeout is terminal until DeviceKit drains the slot and IOMMU domain. Successful zone commands complete in the same hardware-queue ring as data commands, so multi-queue submission never creates a second completion ordering domain.
        """#)

        DocText(#"""
        The present evidence is portable simulation evidence plus the package's QEMU NVMe block fixtures. It proves exact discovery, encoding, validation refusal and completion routing in the driver. It does not yet prove a physical zoned SSD, a booted Tarwin storage stack or power-loss behavior of real zoned media. Those remain acceptance obligations rather than facts this documentation may claim.
        """#)
    }
}
