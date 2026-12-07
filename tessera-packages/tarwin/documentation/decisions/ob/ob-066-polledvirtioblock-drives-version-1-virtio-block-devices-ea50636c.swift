import DocKit

/// DocKit conversion of `OB-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-066 — PolledVirtioBlock drives version 1 virtio block devices only (MMIO register layout…", path: "tarwin/decisions/ob/ob-066-polledvirtioblock-drives-version-1-virtio-block-devices-ea50636c")
enum DecisionOB066PolledvirtioblockDrivesVersion1VirtioBlockEA50636C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PolledVirtioBlock` drives version 1 virtio block devices only (MMIO register layout version 2, or the PCI common, notification and device configuration structures located at boot): reset, feature negotiation (VERSION_1 required, ACCESS_PLATFORM, BLK_SIZE and FLUSH accepted when offered, a read-only device refused), one split queue of four descriptors with interrupts suppressed and MSI-X vectors unset, one request in flight. Flush is a successful no-op on a device that does not offer it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtual machine profiles boot from virtio-blk. Legacy (pre-1.0) devices use guest-physical page frame numbers and a different layout and are not offered by the reference VMM. A device without FLUSH has no volatile cache the driver could ask it to empty.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 456, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
