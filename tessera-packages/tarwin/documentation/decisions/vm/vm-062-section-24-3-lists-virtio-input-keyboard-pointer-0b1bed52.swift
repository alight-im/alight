import DocKit

/// DocKit conversion of `VM-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-062 — Section 24.3 lists virtio-input: \"Keyboard, pointer, absolute tablet, multi-touch, from…", path: "tarwin/decisions/vm/vm-062-section-24-3-lists-virtio-input-keyboard-pointer-0b1bed52")
enum DecisionVM062Section243ListsVirtioInput0B1BED52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 24.3 lists virtio-input: "Keyboard, pointer, absolute tablet, multi-touch, from MosaicDisplay input routed to the VM's surfaces", and says nothing of what the devices are, how routed input reaches a machine, or what happens to input a guest is not taking. A machine with input (`HostMachineConfiguration.input`, `tvmm run --input <socket>`) has up to four virtio-input devices, one of each `TvmmInputKind` (`tvmm/Sources/TVMM/InputDevices.swift`), in the slots after its folders: a keyboard (keys 1 to 248, the three lock lights, guest-side repeat), a pointer (five buttons, relative X and Y, both wheels with their fine forms), a tablet (five buttons, wheels, absolute X and Y over 0 to 32767) and a touch surface (a direct device with ten type-B slots, contact ids, X and Y over 0 to 32767 and the touch button); `--input-devices` names fewer. The machine does not interpret input: the source is its input router, the one program connected to the machine's input socket (on Tessera MosaicDisplay; `tvmm/Sources/TVMMLinux/InputPorts.swift`), a Unix seqpacket socket tvmm listens on for one connection at a time; a second connection is closed. A message is eight bytes naming the device (its kind, then zeroes) and whole `virtio_input_event`s (`TvmmInputMessage`); from the router it is one update, events the device said it has and then the report event, at most 128 events. A message that is not that ends the connection, and the guest sees none of it. An update is queued whole or not at all (`TvmmInputQueue`, 1024 events a device) and its events reach the driver in order, as many at a time as the driver's buffer holds (the `InputHost` contract no longer promises that an update fits one buffer: Linux posts a buffer an event). A device whose driver has not started takes an update and drops it; a device that holds all it can leaves the router's next message in the socket, so the router sees backpressure rather than loss. Nothing is made up for the guest: no release is synthesized when a router goes away; the router that follows knows what it held down. What a driver writes to a device's status queue goes to the router as a message of that device; the machine keeps the lights a driver set, tells a router that connects which are on, and a device reset turns them off. A stopped machine's input device state (queue positions, configuration selectors, lights, events not yet taken) is in its snapshots, so a machine with input devices is snapshotted and restored like any other; an update still in the socket is the router's. The four coordinates' range and the queue's size are implementation limits.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1927, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
