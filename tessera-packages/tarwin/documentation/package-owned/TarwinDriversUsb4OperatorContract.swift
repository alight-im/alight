import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb4/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "USB4 and Thunderbolt routers", path: "tarwin/drivers/usb4/operator-contract")
enum TarwinDriversUsb4OperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space driver code. `Usb4` is the host-interface and
        control-channel side of DeviceKit.md section 10.2 item 3: the driver of a
        USB4 host router's PCIe function, which discovers the router fabric, and on
        which the tunnel-establishment logic (USB3, DisplayPort and PCIe tunnels,
        with PCIe tunnels behind user approval) is built.
        """#)

        DocText("What is here").docHeading(1).tocID("what-is-here")

        DocMarkdown(#"""
        `Usb4ControlChannel` (`HostInterface.swift`) takes the host interface's
        register block (the NHI behind the function's BAR0), DMA memory and time.
        It programs the control ring pair (ring entries of the transmit and receive
        ring register areas, enabled through the options areas), posts every
        receive frame at start, and from then on `service(now:)` — called on the
        interface's interrupt and on polling — moves queued requests onto the wire,
        retires transmit frames the interface has consumed, takes receive frames
        apart and matches answers to their requests.

        Control channel frames are big-endian, dword-aligned, and end in a
        four-byte big-endian CRC32C of everything before them (decision PD-125);
        ring descriptors and the register block are little-endian. A frame with a
        bad CRC, a bad size, or start and end type fields that disagree is dropped
        and counted, never parsed. A response is matched to its request by route,
        port, space, offset and the two-bit sequence number, never by arrival
        order. An error packet carries no sequence number and answers the oldest
        request still on the wire, as the control channel serializes them.

        Requests wait at most `requestTimeLimitMicroseconds` on the wire before
        being retransmitted, up to `Usb4Limits.retries` times; then they complete
        as `timedOut`. At most four requests are on the wire at once (the sequence
        field is two bits); the rest wait in order. Reads and writes are bounded
        to the wire's sixty dwords.

        Hot-plug events arrive through `service` as `Usb4PlugEvent` values (the
        route of the router reporting, its adapter number, plug or unplug) and are
        acknowledged with the shaped error packet the specification wants, so the
        router raises the next one.

        `Usb4Enumerator` (`Topology.swift`) walks the fabric: the host router's
        configuration space gives its ports, each port's adapter configuration
        space gives its type, a trained lane adapter (a nonzero current speed in
        `LANE_ADP_CS_1`) that is not the router's upstream port leads to the router
        below it. Every router and adapter is read exactly once; what cannot be
        read is listed in `inaccessible` rather than guessed. `readConfig` and
        `writeConfig` are the waited-for form of the channel's operations, pumping
        `service` through a delay source. Device-router enumeration also reads the
        stable router UID and validated DROM identity, so a device is recognised as
        itself rather than as the accidental port at which it appeared.

        `Drom.swift` implements native USB4 router operations over ROUTER_CS_9,
        ROUTER_CS_25 and ROUTER_CS_26, with bounded polling and distinct unsupported,
        operation-failure and timeout evidence. The DROM reader performs the
        architecture's dword-aligned, sixteen-dword-maximum reads, exact arbitrary
        byte alignment and strict revision-3 image validation: UID CRC-8, data
        CRC32C, reserved length bits, entry boundaries, printable ASCII identity
        strings, the USB4 product descriptor and lane-port entries. Well-formed
        unknown entries remain extensibility, but a malformed or corrupt image
        contributes no partial identity. PCIe approval now receives
        `Usb4DeviceIdentity`: silicon vendor/device, stable UID and validated DROM
        names and product identifiers when the router proves them.

        `Usb4Tunneling` (`Tunnels.swift`) establishes USB3, PCIe and DisplayPort
        tunnels: the lane chain to a device router is traced through the topology,
        and every one-directional path is programmed as enabled hop entries in the
        adapters it crosses. USB3 and PCIe use HopID 8 at their protocol adapters;
        DisplayPort uses HopID 9 for its downstream video path and HopID 8 for the
        downstream and upstream AUX paths. A lane in between keeps each tunnel's
        intermediate HopIDs distinct from every other tunnel crossing it, because
        an input HopID is a resource of the adapter it enters. USB3 paths carry
        the machine's own USB controller traffic and need no approval. For PCIe
        both ends' paths are enabled, the device end's link training is asked for,
        and the tunnel is in force only when the LTSSM reaches L0 inside its time
        limit. DisplayPort video is programmed without flow control at priority 1,
        AUX with flow control at priority 2; establishment performs the OUT
        adapter's bounded connection-manager handshake, exchanges the two ends'
        local capabilities into their remote-capability registers, and then enables
        video and AUX at both ends. `establishDisplayPortTunnel` can choose the DP
        IN/OUT adapter pair explicitly, so several display sources are not confused;
        without a choice it uses the first pair not already carrying a tunnel.
        Removal clears hot-plug at the IN end, disables both ends, drops the three
        paths and returns their HopIDs. A failure anywhere leaves nothing
        programmed in force. `Usb4TunnelManager` establishes USB3 wherever a
        device router offers it and applies the PCIe approval of DeviceKit.md
        10.2 item 3 through the `Usb4TunnelPolicy` protocol: the system service
        alone decides, a locked system is never even asked, and a router the
        policy does not approve waits in `pendingApproval` with no PCIe tunnel
        programmed.

        `Usb4ConnectionManager` (`Hotplug.swift`) is the fabric's hot-plug answer.
        `begin()` enumerates once and connects what is there; from then on the
        driver hands it each round's plug events. A plug re-reads only the subtree
        that appeared — one access per router and adapter below the new link,
        never the fabric again — and the policy is applied to the newcomers. An
        unplug retracts the subtree that left: its tunnels are torn down without
        writing to the dead routers (each such write would cost the channel's
        whole retry time), hop entries are cleared only in the routers that
        survive, every HopID is given back, and a pending approval is forgotten
        rather than remembered against the next device on the same port, which is
        another identity even at the same route. `retryPending` asks again for
        what approval deferred, for when the system leaves the locked state.

        A plug event is acknowledged with the shaped error packet the
        specification wants, and the acknowledgement is fire-and-forget: it is
        transmitted once and forgotten, never through the request machinery,
        whose sequence slots and retransmissions exist for packets that expect
        an answer. (An acknowledgement queued as a request held its sequence
        slot for the whole time limit, and four events silenced the channel.)

        Power-down sleep. A power state that removes the host interface's power
        (`suspend(target: .off)`) is quiesced while the hardware is still alive:
        the connection manager tears down every tunnel in force — both ends of
        each, with every adapter write reaching a live router — so a device router
        that keeps its own power through the machine's sleep holds no enabled
        entries of the machine's tunnels, then the control rings are stopped and
        every driver-side ring, request and event fact is forgotten, since none of
        it describes the interface that comes back. Interrupt rounds while the
        interface is powerless are completed without touching hardware that is not
        there. `resume()` treats the returned interface as fresh hardware: it is
        reset again, the rings are programmed into it, and the fabric is read and
        connected anew — what arrived or left while the machine slept needs no
        events, because the fresh enumeration is the fabric exactly as it is, and
        a tunnel the policy approved before sleep is approved again without asking
        because the policy object is the system service's live one. Context-
        retaining states (`idle`, `standby`) keep the old behavior: the host
        router stays powered as the fabric's wake source and resume services what
        accumulated.

        `Usb4HostDriver` (`Driver.swift`) is the DeviceKit driver of the host
        interface's PCI function (class `0x0c0340`). The driver runtime supplies
        BAR0, DMA memory in the slot's IOMMU domain, the interrupt, time and the
        system service's live tunnel policy through `Usb4Environment`. Start
        resets a version 2 or later host router, programs the control rings,
        binds their interrupt, enumerates the fabric once and applies the tunnel
        policy; each interrupt round clears the control-ring interrupt status,
        services the control channel and answers the plug events it carried.
        Approval deferred because the system was locked is retried through
        `systemUnlocked`. A normal stop disables the rings and clears their
        register entries before their DMA memory can be released; removal does
        not write to hardware that has gone. In a context-retaining sleep state
        the host router stays powered as the fabric's wake source, and resume
        services what accumulated; a power-down sleep tears the tunnels down,
        forgets the interface's state and rebuilds both at resume, as above.
        """#)

        DocText("What is not here yet").docHeading(1).tocID("what-is-not-here-yet")

        DocMarkdown(#"""
        DisplayPort bandwidth allocation mode, display-policy driven pairing and
        activation, USB3 isochronous bandwidth allocation and reclaim, interdomain
        service, retimer access, and protocol-ring tunnel data paths beyond the
        control channel.
        """#)

        DocText("Simulation").docHeading(1).tocID("simulation")

        DocMarkdown(#"""
        `Usb4Simulation` is a memory-backed host interface plus a router network:
        the NHI emulation consumes posted transmit descriptors, answers their
        packets through the network, fills posted receive descriptors with the
        answers and with plug events the routers raise, models native router
        operations including DROM_READ, and can be told to corrupt a frame, go
        silent or leave an operation valid forever. Tests cover the wire formats (including the CRC32C
        vector), read/write round trips, refusal of absent routers, retries after
        corruption, timeout of a dead fabric, fabric enumeration with bounded
        access counts, and plug/unplug events in both directions. `HotplugTests`
        runs the connection manager over it: a router plugged in later is
        enumerated and tunneled, an unplugged one loses its tunnels, its HopIDs
        and its pending approval without a write to the dead, a replacement on
        the same port is asked and connected anew, a locked system's deferrals
        are retried at unlock, and a rescan costs the accesses of the subtree
        that appeared rather than the fabric's.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
