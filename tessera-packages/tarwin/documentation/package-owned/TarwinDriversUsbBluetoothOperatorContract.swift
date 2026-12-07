import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-bluetooth/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "UsbBluetooth", path: "tarwin/drivers/usb-bluetooth/operator-contract")
enum TarwinDriversUsbBluetoothOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic driver for Bluetooth controllers on USB (DeviceKit.md 10.2 and
        section 15, `Bluetooth`: "HCI transports over UART, USB, SDIO, PCIe"): the
        USB transport of the host controller interface (Bluetooth Core 5.4, Vol 4,
        Part B), which is what dongles and the combined radios of laptops present
        when they need no firmware from a vendor's driver. The driver is a
        transport and nothing else: the host stack is the Bluetooth service's
        (Tarwin.md 4.2, DeviceKit.md section 15), and no HCI command is sent that
        the service did not send. Decisions PD-085 to PD-088 record what the
        specifications leave open.

        - `BluetoothTransport` (its own target) is the `Bluetooth` family as a
          transport driver registers it: `BluetoothTransportDescription`, the
          counters, the `BluetoothTransportEndpoint` control interface, and the
          stream wire both sides of the transport's ring pair speak: HCI packets
          whole, header first, in runs of 64-byte records (`BluetoothPacket`,
          `BluetoothFragment`), a loss report for a packet that did not reach the
          controller (`BluetoothTransportEvent.lost`), and `BluetoothPacketAssembler`,
          which puts either direction back together and drops what is no packet.
        - `UsbBluetoothFunction` is one controller as its configuration descriptor
          describes it: the interface of class E0/01/01 with the interrupt endpoint
          for events and the bulk pair for data, and whether commands are addressed
          to the device (a device that is nothing but a controller) or to the
          interface (inside a composite device).
        - `UsbBluetoothDriver` is the driver of one controller. It holds the client
          end of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) and
          serves the driver end of the transport's ring pair. `service()` is one
          turn of its loop, to be called when either ring has news; it never waits.
          A command is one class request on the default endpoint, one at a time; a
          data packet is one bulk transfer. Events and data are cut out of their
          pipes by their headers, wherever the controller ends its transfers, and
          reach the service in the order they completed. Packets are held back,
          never dropped: a service that does not read keeps the receive transfers
          off the bus, and a controller that does not take data keeps the service's
          records in its ring. A packet the controller refused is reported lost
          and the transport goes on; a halted endpoint is recovered. `suspend`
          takes the transfers off the bus and `resume` puts them back, data that
          was under way first. A controller that resumes itself by remote wakeup
          is put back on the bus as soon as the USB core reports it, with packets
          that waited while it slept following in order.
        - `UsbBluetoothNodeDriver` is the DeviceKit driver of the controller's
          node, the device's or the interface's: probe, start, the registered
          `Bluetooth` endpoint, stop, suspend, resume and removal. The node is
          wake-capable when the controller's configuration advertises remote
          wakeup, and the driver declares the Bluetooth wake event.
        - `UsbBluetoothSimulation` is a Swift model of such a controller for
          `UsbSimulation`'s controller: it checks every command's addressing and
          length and every data packet against its buffer size, answers Reset,
          Read Buffer Size, Read BD_ADDR and Write Loopback Mode (local loopback
          returns data with its Number Of Completed Packets event), and can refuse
          a command, stall, hold its output, burst its input and put several
          packets in one transfer.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `tests/UsbBluetoothTests`: the wire, descriptor parsing, the driver against
        the simulated controller on a simulated xHCI controller, the node driver,
        `VoiceTests` (the settings, selection and refusal, voice both ways and
        across a suspend, whole-packet frames, loss past what the pipe holds) and
        `ScaleTests`, the benchmarks: a data packet through the controller and
        back and a command with its answer cost the same after tens of thousands
        as at the start.

            nice -n 10 swift test -j 2 --filter UsbBluetoothTests.DriverTests
        """#)

        DocText("Voice").docHeading(1).tocID("voice")

        DocMarkdown(#"""
        Synchronous voice (SCO and eSCO) is a kind of the stream
        (`BluetoothPacketKind.synchronous`, the UART transport's indicator 3, in
        the HCI synchronous data packet's 3-byte header form of Part E) and the
        second interface's isochronous endpoints carry it. HCI says nothing about
        bandwidth, so the service chooses it: `selectVoice(setting:)` indexes the
        settings the description names, smallest bandwidth first, and setting
        zero gives the pipe back. The driver switches the interface with
        SET_INTERFACE and keeps isochronous transfers of either direction on the
        bus while a setting is active. The pipe is a byte stream like the bulk
        one, but a frame carries whole packets only — one that does not fit waits
        whole for a later frame — and a lane with nothing to send carries empty
        frames, so the controller never hears a gap. Synchronous data has no
        flow control: what arrives beyond what the pipe holds is lost as it
        arrives and reported, and what a failure or a suspend took off the bus is
        lost rather than sent after the gap. Voice the controller routes to a
        codec of its own (PCM, I2S) needs nothing of the transport, and a
        controller inside a composite device whose node does not reach the voice
        interface is driven without voice, as one that has none.
        """#)

        DocText("Not written").docHeading(1).tocID("not-written")

        DocMarkdown(#"""
        - Vendor bring-up: controllers that need firmware or a patch loaded before
          they answer HCI (most combined Wi-Fi and Bluetooth radios) need a
          vendor's driver, which outranks this one by its match score.
        - The Bluetooth service itself (the host stack, pairing storage, profiles)
          is no driver and is not in this package.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
