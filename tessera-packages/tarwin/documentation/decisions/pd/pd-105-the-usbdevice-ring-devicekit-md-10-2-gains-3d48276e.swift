import DocKit

/// DocKit conversion of `PD-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-105 — The UsbDevice ring (DeviceKit.md 10.2) gains operation 12, reset, which DeviceKit.md…", path: "tarwin/decisions/pd/pd-105-the-usbdevice-ring-devicekit-md-10-2-gains-3d48276e")
enum DecisionPD105TheUsbdeviceRingDevicekitMd103D48276E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The `UsbDevice` ring (DeviceKit.md 10.2) gains operation 12, `reset`, which DeviceKit.md does not list: a class driver cannot otherwise make a device re-enumerate, and USB DFU 1.1 (sections 5.1 and 7) has the host reset the device after DFU_DETACH and after manifestation. Choices: (1) the request completes when the host has taken it, and the reset is done in the controller's next `service()` (`XHCIController.requestReset`, `busWorkWaiting`), which the host driver runs at once after pumping the session, so no interrupt is waited for. (2) The device leaves the bus as if unplugged: its slot is disabled, every session on it ends (waiting transfers complete `deviceRemoved`), its nodes are unpublished, and what answers after the port reset is enumerated as a new device with new nodes; nothing of the old descriptors is kept, since a device may answer its reset as another device. (3) Only that port is reset: a root port with PORTSC port reset (also on a trained USB 3 link), a hub port with SET_FEATURE(PORT_RESET) whatever the hub's speed; hubs and neighbours are not touched. A device that left before its reset is not brought back, and one that fails enumeration is reported refused like any other. (4) The device's own session may reset it. An interface-scoped session may only when one of its interfaces is a device firmware upgrade interface (class 0xFE, subclass 1), because a reset takes the device from every other interface's driver and only that class has the host reset the device; any other interface session is refused `notPermitted`. (5) The cost is one device's enumeration and does not grow with earlier resets or with the other devices on the bus (`ResetTests.testResetCostStaysFlat`). Verified by `ResetTests` on the simulated xHCI: root ports at both speeds, below USB 2 and USB 3 hubs, a device that changes its descriptors, an unplug before the reset, and through `XHCIHostDriver`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2601, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
