import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-net/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "UsbNetwork", path: "tarwin/drivers/usb-net/operator-contract")
enum TarwinDriversUsbNetOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic class driver for USB network adapters (DeviceKit.md 6.4,
        Tarwin.md 21.4): functions of the Ethernet Control Model (CDC ECM 1.2) and
        the Network Control Model (CDC NCM 1.0), which is what USB Ethernet
        adapters, docks and tethered phones present when they need no vendor
        driver. Decisions PD-057 to PD-060, PD-062 and PD-063 record what the specifications leave
        open.

        - `UsbNetworkFunction` is one function as its configuration descriptor
          describes it: the communication interface, the data interface its Union
          descriptor names with the setting that has the bulk pair, the
          notification endpoint, and the Ethernet Networking and NCM descriptors.
          Descriptors that leave out what the class requires describe no function.
        - `NetworkBlockParameters`, `NetworkBlockWriter` and `networkBlockFrames`
          are NCM's 16-bit and 32-bit transfer blocks: what the function says about
          its blocks, a block built from frames to those rules, and the frames of a
          received block, which is checked whole before anything in it is used. The
          driver keeps the interoperable initial 16-bit format wherever the
          function has it and selects the 32-bit format for a function without it.
          Frame check sequences follow the NDP signature: sent blocks can carry
          them (`UsbNetworkConfiguration.frameChecks`), short frames are padded
          before the check as 802.3 requires, and a received frame whose check
          fails is dropped without condemning the rest of its block. A function
          with the CRC-mode control is asked for the same mode while its data
          interface is idle.
        - `UsbNetworkDriver` is the driver of one function. It holds the client end
          of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) scoped to
          the function's interfaces and serves the driver end of one network ring
          pair (`TarwinNetWire`). `start()` brings the function up: hardware
          address, idle setting, block parameters, frame-carrying setting, packet
          filter. `service()` is one turn of its loop, to be called when either
          ring has news; it never waits. Its result carries events (`ready` with
          the registration for the network stack, link and speed changes, failure,
          removal) and which peer to notify. `setFilter`, `suspend` and `resume`
          are the stack's and the power manager's requests. A function whose
          configuration advertises remote wakeup is a wake source: network input
          resumes a suspended adapter, and the driver's own restart of its
          transfers follows the device's wake rather than a later host resume.
        - `NetworkInterface` (the bus-independent `drivers/network-interface`
          package) is the `NetworkInterface` family
          (DeviceKit.md 11.2) as a driver registers it: what the interface is
          (hardware address, transmission unit range, queues, offloads), its link
          and counters, the receive filter, and `framesWaiting(queue:)`, the
          stack's signal that the queue's ring has news. Frames themselves go
          through the ring pair, never through the endpoint.
        - `UsbNetworkNodeDriver` is the DeviceKit `Driver` of the function's node,
          the communication interface. `start` connects the node's `UsbDevice`
          endpoint, opens the ring session, brings the function up within a bounded
          time, publishes `net.macAddress` and registers the family; `stop` closes
          the session once; `suspend` and `resume` take the function's transfers
          off the bus and put them back; `prepareForRemoval` and an unplugged
          device end the interface, whose endpoint then answers `deviceRemoved`.
          `sessionSignalled()` is what the driver's port loop calls when the USB
          host signals the session.
        - `UsbNetworkEnvironment` is what the driver runtime provides: the session
          ring and transfer memory, the interface's ring pair with its frame memory
          and epoch, the wait for the session's signal during bring-up, and the
          signals to the stack.
        - `UsbNetworkFrameMemory` is the frame memory the interface was granted, as
          the driver process has it pinned; the environment provides it.
        - `UsbNetworkSimulation` is `SimulatedNetworkAdapter`, a model of an ECM or
          NCM adapter for the USB simulation (`drivers/usb`, `UsbSimulation`),
          written from the class specifications. It reports what the host did that
          they forbid.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
            nice -n 10 swift test -j 2 --filter UsbNetworkTests.DriverTests
            nice -n 10 swift test -j 2 --filter UsbNetworkTests.NodeDriverTests

        `DriverTests` run the driver against the adapter model through the USB
        driver's real ring session and the simulated xHCI controller; `BlockTests`
        and `FunctionTests` cover framing and descriptors, with hostile input;
        `ScaleTests` are the benchmarks: a frame costs the same after tens of
        thousands as at the start, in both directions and both models.
        `NodeDriverTests` run the DeviceKit driver the same way, from the node's
        properties to frames through the registered interface, with its own
        benchmark of a frame's cost through the interface.
        """#)

        DocText("Not written").docHeading(1).tocID("not-written")

        DocMarkdown(#"""
        A conformer of `UsbNetworkEnvironment` over the driver runtime, which does
        not exist yet.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
