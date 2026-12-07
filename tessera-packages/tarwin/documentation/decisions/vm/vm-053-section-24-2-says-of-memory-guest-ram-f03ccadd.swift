import DocKit

/// DocKit conversion of `VM-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-053 — Section 24.2 says of memory \"Guest RAM from anonymous memory objects; ballooning and…", path: "tarwin/decisions/vm/vm-053-section-24-2-says-of-memory-guest-ram-f03ccadd")
enum DecisionVM053Section242SaysOfMemoryF03CCADD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.2 says of memory "Guest RAM from anonymous memory objects; ballooning and free-page reporting" and section 24.3 gives virtio-balloon "Free-page reporting"; no machine had the device. Every KVM-hosted machine now has a `VirtioBalloon` at PCI slot 29 (disks take slots 2 to 28, one fewer than before). `MemoryBalloon` (`TVMMLinux/Hosts.swift`) gives each page the guest inflates and each extent it reports back to the host through `TvmmHostGate.discard` (the KVM gate drops the pages of its anonymous mapping, the VMX monitor gate those of its shared mapping); a page given back reads as zeroes and takes storage again when the guest writes it. `HostMachineControl.setBalloon(bytes:)` sets the size asked of the guest and `memory` reports the size asked, the size reached, the bytes given back and the bytes the host holds. The device offers deflate-on-OOM, so a guest short of memory takes pages back itself. The reporting queue is accepted at index 4, its position among the five queues the device type defines, or at index 2, its position among the queues this device has, whichever the driver enables first; the other is then refused. The device gives a stopped-state record (queue positions, size asked, size reached); a discarded page counts as written for incremental snapshots; and a restore leaves pages of zeroes without storage, so a machine restored with its balloon up does not hold the balloon's pages.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the mechanism and not the host action or the control surface. Dropping the pages is what makes ballooning return memory to the host instead of merely withholding it from the guest. Linux numbers the queues a device has consecutively, so its reporting queue arrives at index 2; accepting only index 4 would leave free-page reporting off for the guest the milestone names. The asked size is the host's and survives a driver reset; the reached size is the driver's and does not. A fixed slot keeps the snapshot shape independent of the disk count. Older snapshots do not restore into the new shape: the occupied-slot mask differs. Tested by `tvmm/tests/TVMMTests/LinuxMemory.swift` and `tvmm/tests/TVMMTests/Balloon.swift`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1918, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
