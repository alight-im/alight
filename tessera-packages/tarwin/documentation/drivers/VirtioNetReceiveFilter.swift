import DocKit

/// How the virtio-net guest driver implements the network-interface family's
/// exact receive-filtering semantics over the device's best-effort hardware
/// filtering.
@DocPage(title: "virtio-net receive filtering", path: "tarwin/drivers/virtio-net-receive-filtering")
enum VirtioNetReceiveFilterPage {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Virtio-net filters reception in two places, and the distinction matters. The device's control virtqueue carries best-effort filtering commands — the specification's own note says unwanted packets can still arrive — while the `NetworkInterface` family contract is exact: unicast to the station and broadcast always pass, nil multicast evidence passes every group address, an empty list passes none. Exactness therefore never depends on the device. The software admission test of `NetworkReceiveFilter.accepts` decides every received frame on the ring path, and the hardware program exists only to keep unwanted traffic off that ring.
        """#)

        DocText("What is negotiated and what is not").docHeading(1).tocID("negotiation")

        DocText(#"""
        The driver negotiates VIRTIO_NET_F_CTRL_RX whenever the device offers it with the control virtqueue it depends on, and never negotiates VIRTIO_NET_F_CTRL_VLAN or VIRTIO_NET_F_CTRL_RX_EXTRA. VLAN filtering is refused because the family contract has no VLAN filtering at all: a negotiated device starts with an empty VLAN table and drops every tagged frame, which would silently eat the tagged traffic Tarwin's network stack handles in software. The extra suppression modes are refused because no family state needs them — all-multicast off with an exact group table already suppresses unwanted multicast, and the driver never suppresses the unicast or broadcast reception the family mandates. Every one of these commands shares the control queue with multi-queue activation and RSS configuration, so the feature is masked against the concrete offer exactly as those are: no control virtqueue, no filtering commands.
        """#)

        DocText("The translation").docHeading(1).tocID("translation")

        DocText(#"""
        The family-to-wire mapping is small and total. The promiscuous bit is VIRTIO_NET_CTRL_RX_PROMISC. Nil multicast evidence is VIRTIO_NET_CTRL_RX_ALLMULTI on; any other list is all-multicast off with the exact group addresses programmed into the device's multicast table through VIRTIO_NET_CTRL_MAC_TABLE_SET. The unicast table is always empty because the device already passes the station's configured address by the specification's own drop rule, and no family state admits a second individual destination. Broadcast needs no programming: the only mechanism that could block it lives in the unnegotiated extra feature. Because the table command carries both tables in one command-specific data block, its driver requirements are validated at construction — the first table's entries never carry the group bit and the second table's always do, so a malformed filter program is unrepresentable rather than something the device refuses after the fact.
        """#)

        DocText("Ordering and refusal").docHeading(1).tocID("ordering")

        DocText(#"""
        A filter change is a program, not a single command, and its ordering is chosen so admission never narrows before the replacement evidence exists. Filtering tables are written before the mode commands that consult them: turning all-multicast off before the group table is in place would drop frames the filter admits, while the reverse order merely over-admits for a few microseconds, which the software admission test covers exactly. One command is outstanding on the control queue at a time across all three kinds — filtering, activation and RSS — because the queue is one device endpoint and interleaving would make a completion's ordering evidence ambiguous.
        """#)

        DocText(#"""
        These commands are best-effort in both directions: a device may refuse one with VIRTIO_NET_ERR. A refusal is not retried blindly and not hidden. It abandons the rest of the program, leaves the in-force state exactly as the device last acknowledged it, and the divergence stays visible in the steering lane's convergence test until the next family filter change re-derives a complete program against the true in-force state. Malformed completion evidence — a wrong write count or an acknowledgement byte that is neither answer — breaks the whole device composition closed, because from that point the evidence can no longer say what filtering the device applies. A device reset returns the lane to the specification's reset state: every mode off, both tables empty, nothing in flight.
        """#)

        DocText("Devices without filtering").docHeading(1).tocID("software-only")

        DocText(#"""
        A device that does not offer CTRL_RX loses nothing of the family contract. The specification forbids issuing the commands without the feature, so the composition accepts filter targets as a no-op: the hardware passes everything it would have passed in the most permissive mode, and the residual software filter drops exactly what the family refuses. Hardware filtering is an admission optimization; correctness was never allowed to depend on it.
        """#)
    }
}
