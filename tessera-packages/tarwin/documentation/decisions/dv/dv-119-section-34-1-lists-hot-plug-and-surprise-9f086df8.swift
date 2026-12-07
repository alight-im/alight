import DocKit

/// DocKit conversion of `DV-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-119 — Section 34.1 lists \"hot-plug and surprise removal\" in the Devices suite and does not…", path: "tarwin/decisions/dv/dv-119-section-34-1-lists-hot-plug-and-surprise-9f086df8")
enum DecisionDV119Section341ListsHotPlug9F086DF8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 34.1 lists "hot-plug and surprise removal" in the Devices suite and does not say what plays the slot or the hand. On target (`device.hotplug-removal`, `conformance/guest/Sources/GuestCases/DeviceHotPlug.swift`, `conformance/check-device-hotplug-guest.sh`, aarch64) the slot is QEMU's PCI Express root port behind the SMMUv3 and the card a virtio-blk function. The check script is the operator: the image writes a request into the root port's Interrupt Line register (low four bits: a card, or the attention button; high four: a sequence number), the script reads it with `info pci` on QEMU's monitor and answers with `device_add` or `device_del`. Each card gets its own drive over one image file. The surprise removal is the slot's power cut by a Slot Control write made behind the controller's back. The driver instance is an object of the image and the slot is polled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The case needs a party outside the guest, and the machine has no channel from guest to operator; a register the firmware-facing software owns and the monitor already prints needs no device added to the machine. QEMU answers `device_del` on a powered slot only by pressing the button, and removes a card when the slot's power and power indicator go off, so cutting power is the only removal the machine offers that the controller did not ask for; what the controller then sees (presence and link drop, function gone) is what a pulled card shows. QEMU releases a removed card's drive some time after the card left the bus and refuses a second card on it until then, hence one drive per card; the file is the same, so data written through one card is read through the next. Interrupt-driven slot events and a driver process wait for the kernel image, as for DV-116.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2689, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
