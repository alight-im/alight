import DocKit

/// Conceptual architecture of the NAT engine behind a guest's virtio-net
/// device: what the link is, what the engine terminates and what it never
/// does, for both address families.
@DocPage(title: "TVMM network address translation", path: "tarwin/tvmm/nat")
enum TVMMNat {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A virtual machine's default network attachment is a private link whose only other station is the NAT engine. The engine is not a packet forwarder. It terminates every flow itself and re-originates the traffic on the host's own sockets, so the world sees the host's address, the guest sees a well-formed small network, and nothing reaches the guest that the guest did not ask for. This shape is deliberate: a forwarder would have to route, and routing would make the guest's reachability depend on the host network's cooperation, which a virtual machine monitor cannot promise.
        """#)

        DocText("The IPv4 link").docHeading(1).tocID("ipv4-link")

        DocText(#"""
        On IPv4 the link is one private subnet. The engine answers address resolution only for its own stations, leases the guest exactly one address over DHCP, and answers its own echo requests. TCP connections end at the engine: bytes are held, never frames, and what a host socket refuses stays held within the window the guest was told, so nothing is silently dropped between the two ends. UDP datagrams and echo requests travel on host datagram sockets keyed by the guest's port, with the quietest flow evicted when the bounded table fills. The name server the lease advertises is translated onto the host's real resolver, so a guest's DNS reaches the same answers the host would get without the host's resolver address ever being exposed as a routable destination.
        """#)

        DocText("The IPv6 link").docHeading(1).tocID("ipv6-link")

        DocText(#"""
        On IPv6 the same link carries stateless autoconfiguration instead of a lease, because that is what the family does. The engine answers router solicitations with an advertisement carrying the link's unique-local /64, its MTU, its link-layer address and the name server, and it refreshes that advertisement well inside the announced router lifetime so a guest never ages its default route out while the machine runs. Neighbour discovery is answered only for the engine's own stations and never for the unspecified address, because duplicate detection can never collide with a station the engine owns. The advertised name server is the same translation as on IPv4: the question goes to the host's IPv4 resolver, and the answer comes back wearing the IPv6 name-service station's address, so the family of the host's resolver is the guest's never to know.
        """#)

        DocText(#"""
        Forwarding validates the guest's station rather than a single address, because an autoconfiguring guest chooses its own interface identifiers and may hold several at once. Any source inside the prefix that is not one of the engine's own addresses is forwarded for; link-local, multicast, foreign-prefix and on-link destinations are nowhere, and connections to them are refused rather than blackholed. The advertisement clock is lazy: the engine asks the host for ticks only once the guest has sent its first IPv6 frame, so a machine whose guest never uses the family pays nothing for it.
        """#)

        DocText("Checksum and framing honesty").docHeading(1).tocID("checksum-honesty")

        DocText(#"""
        IPv6 makes transport checksums mandatory, and the engine treats them that way in both families: every transport message it emits is either sealed whole or carries exactly the partial sum virtio's checksum offload contract names, never an approximation. What the engine generates that outgrows the link is fragmented in the standard form — each non-final piece a multiple of eight bytes — because a router never fragments in transit but an endpoint may fragment what it originates. ICMPv6 errors are not carried at all: they quote flow state the host sockets cannot supply, and a silence is more honest than a lie.
        """#)

        DocText("Shared bounds").docHeading(1).tocID("shared-bounds")

        DocText(#"""
        The two families share the connection and datagram table limits rather than each having its own, so a guest cannot double its allowance by dual-stacking. Eviction is by quietest use across both families. The per-connection memory bound is independent of flow count, the TCP retransmission machinery is one state machine parameterized by family rather than duplicated, and host socket capability is discovered by refusal: a host without IPv6 refuses the guest's v6 connections exactly as it refuses destinations it cannot reach, while the guest's router, advertisements and name translation keep standing.
        """#)
    }
}
