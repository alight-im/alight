import DocKit

/// Package-owned composition contract converted from `tessera-packages/tarwin/tarwin-net/COMPOSITION.md`.
///
/// The conversion preserves the source prose, tables, links, decision records and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-net composition layer — skeleton design", path: "tarwin/net/composition-layer-source-contract")
enum TarwinNetCompositionLayerSourceContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Lane ownership granted seq 442. This document fixes the object model before
        code; each section names the mechanism modules it composes. Spec sources:
        Tarwin.md §21.2/§21.4/§21.5, DeviceKit.md §11.2, LibTessera.md §15.
        """#)

        DocText("1. Interface object model").docHeading(1).tocID("1-interface-object-model")

        DocMarkdown(#"""
        `NetInterface` — kernel object per registered driver interface. State:
        - identity: composition-assigned UTF-8 name (the BindToInterface string
          identity), hardware address, MTU range, interface index, epoch counter
          (increments on driver restart; every dependent object keys off it —
          NeighborTable, reassembler, listener bindings already epoch-aware)
        - capabilities: checksum/TSO/GRO/VLAN offloads as declared by the driver
          (DeviceKit §11.2 registration); **new**: offload enumeration struct, since
          today checksum is software-always and `UdpOffload` is unwired
        - queues: one TX/RX ring pair per hardware queue (`InterfaceTx`, `RxRing`
          mechanism exists); RSS hashing/steering is composition-new
        - addresses: assigned v4/v6 addresses with lifetimes from `RouterDiscovery`
          (SLAAC) and DHCP (user space, arrives via service)
        - link state and speed, statistics counters

        Composition decisions:
        1. One `NetInterface` object per driver registration; the network service
           (policy owner) references interfaces by index.
        2. Epoch discipline is already the mechanism convention — composition only
           serializes epoch bump + dependent-state discard.
        3. Loopback is a `NetInterface` with no driver rings — required for the
           ≤ 8 µs TCP target (§21.6) and `tessera.network.local` enforcement.
        """#)

        DocText("2. Endpoint plumbing").docHeading(1).tocID("2-endpoint-plumbing")

        DocMarkdown(#"""
        `Endpoint` objects per LibTessera §15: create/bind/listen/accept/connect/
        send/receive/sendTo/receiveFrom/sendMany/receiveMany/shutdown/options.
        Composition wiring over existing mechanism:
        - accept: `TcpListener` + `TcpService` + `EndpointAccept` (exists)
        - stream I/O: `EndpointSend`/`EndpointReceive`/`EndpointShutdown` (exists)
        - datagram: `DatagramSend`/`DatagramReceive`/batch (exists)
        - connect: `TcpConnection` active open + UDP default-peer binding
          (mechanism exists; completion plumbing landed as NetPump transition drain)
        - options → mechanism map (AUDIT.md finding 13): NoDelay →
          `TcpConnection.corkSmallWrites` (landed), KeepAlive×4 →
          `TcpConnection.keepalive` (landed), TcpUserTimeout →
          `TcpConnection.userTimeout` (landed, RFC 5482 ceiling), Ttl/HopLimit →
          egress, Multicast* exist, ReceiveTimestamps exist,
          BindToInterface → route constraint, Broadcast → UDP flag + route check,
          DualStack/IpV6Only/ReuseAddress → binding table policy
        - entitlement checks at create/bind/listen per §21.3
        - `EndpointInfo` topic: byte counters landed (`TcpConnection.bytesSent/bytesReceived`,
          application-level payload); state enum mapping and topic struct are endpoint plumbing
        """#)

        DocText("3. Pacing enforcement").docHeading(1).tocID("3-pacing-enforcement")

        DocMarkdown(#"""
        The reason this lane owns composition: BBRv3/Prague/fair-queuing all gate on
        departure-time enforcement. Design:
        - `InterfaceTx` already honors `notBefore` per packet and fair-queues per
          flow with background yield (mechanism, tested)
        - composition supplies departure times: congestion control produces a rate
          → per-packet `notBefore = max(now, lastDeparture + len/rate)`; cubic
          derives pacing from cwnd/srtt (Linux-style 1.25x headroom decision TBD),
          Prague from its control law, BBRv3 from its model pacing_gain
        - flow identity for fair queuing: 5-tuple hash, composition-owned
        - QUIC's per-packet transmit time (§21.5, NET-047) is given per message on
          a datagram send and becomes the earliest `notBefore`; the flow's pacer
          schedules from it, so the kernel rate still holds
        - enforcement point: the pump loop composition drives — interface objects
          serialize connection pumps, timer wheel feeds RTO/persist/TLP/keepalive/
          cork deadlines
        """#)

        DocText("4. Composition runtime shape").docHeading(1).tocID("4-composition-runtime-shape")

        DocMarkdown(#"""
        Single serialized network task per interface generation (matches the
        mechanism layer's caller-serializes convention). Input path: RX ring →
        checksum/protocol demux → reassembly (`IpReassembler`) → the landed
        `NetPump.inputWire` chain: TCP connections first, listeners on tuple miss,
        UDP mailboxes, ICMP errors by embedded tuple feeding PMTUD downward.
        ICMPv6-ND (`Neighbors`) sits beside this chain as before.
        """#)

        DocText("5. Implementation order").docHeading(1).tocID("5-implementation-order")

        DocMarkdown(#"""
        1. ~~Interface object + loopback + offload capability struct~~ LANDED:
           `NetInterface` (object model, epochs, lifetimes, stats, loopback kind) in
           NetInterface.swift. Loopback composition carries the same bounded
           departure-time/fair-queue transmit object as a ring-backed interface;
           its drain is input reinjection in the serialized pass, never an unqueued
           bypass. Driverless loopback registrations declare no hardware offloads.
        2. Pump/timer runtime + pacing enforcement (unblocks BBRv3 wiring) —
           IN PROGRESS: TimerQueue (deadline registry), ConnectionTable (noncopyable
           connection slab, generation-checked ids, exact-tuple hash demux and
           constant-time slot recycling), NetPump (paced egress: all
           emission — connect/write/finish/pump — routes through one pacer;
           timer-driven cycles; reversed-tuple input demux) landed.
           Done since: control-law rate computation feeds setRate through rearm;
           listeners integrate into the same cycle — registration, paced SYN/ACK
           egress, deadline-driven retransmission through the shared timer queue,
           promotion inserting established connections into the table with accept
           notification. UDP integrated: mailbox registration and input demux, paced datagram egress with per-flow shaping. Interface queue publication proven: pump egress publishes onto NetTxBridge and the queue scheduler drains wire frames honoring departure times, pool-full backpressure reaching the pump closure (NetTxBridgePumpTests). MPTCP composition landed ahead of order (item 7): session adoption, pipe data plane, scheduler, FASTCLOSE/TCPRST/PRIO/ADD_ADDR lifecycle, checksums, loopback reinjection — all pump-level and wire-proven.
        3. Endpoint connect plumbing + option map
        4. ~~ICMP error demux + PMTUD~~ done (NetPump.inputIcmpError, reduceMtu)
        5. ~~UDP offload integration (capabilities-gated)~~ LANDED: checksum and
           segmentation capabilities are registration-derived in the worker, software
           splitting honors the composition-selected link MTU, hardware resegmentation
           metadata rides TX records, and reported coalesced receive trains split only
           when UDP segmentation receive offload belongs to the interface generation.
           A coalesced TCP train (receive coalescing plus checksum, decision NET-035)
           is not split: it reaches its connection once, as the one segment it
           stands for.
        6. ~~RSS input steering~~ LANDED: NetInterface carries the programmed key and
           indirection table, registration-based worker composition refuses hardware
           whose steering cannot be reproduced, and multi-lane input drains round-robin
           by reclassified flow lane.
        7. MPTCP composition (largest; has its own design round) — substantially
           landed per item 2; remaining work is protocol-edge conformance, not first
           composition.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
