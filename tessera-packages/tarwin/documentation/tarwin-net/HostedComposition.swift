import DocKit

/// Hosted networking composition: tarwind's BSD-socket broker, its policy
/// boundary and the native worker's loopback composition.
@DocPage(title: "Hosted Tarwin networking", path: "tarwin/net/hosted")
enum TarwinNetHostedGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Hosted Tarwin has two deliberate networking surfaces. The native endpoint composition runs one serialized `NetWorker` generation inside the hosted kernel and reinjects loopback egress because there is no real driver transmit bridge. External networking uses the HS-012 shortcut: tarwind opens one non-blocking BSD socket for each endpoint and applies Tarwin policy before the socket call. The shortcut is not a substitute for the native stack; it is the external reachability path of the hosted product until a real hosted network-device bridge exists.
        """#)

        DocText("One broker opens sockets").docHeading(1).tocID("socket-broker")

        DocText(#"""
        `HostedNetwork` is the only place hosted Tarwin opens host sockets. It creates non-blocking, close-on-exec stream, listener and datagram sockets and suppresses SIGPIPE. Applications never receive ambient host authority: every connect, listen, datagram bind, multicast join, datagram emission, accepted peer and received datagram is checked against `NetPolicy` or reply authority first. When policy denies a flow, the implementation must not reach `socket` or `setsockopt` for that flow.
        """#)

        DocText(#"""
        Endpoint families are exact. IPv6 sockets are explicitly IPv6-only on every host so behavior does not depend on a host dual-stack default. An unscoped IPv4-mapped IPv6 peer is normalized to the IPv4 transport it names. Scoped IPv6 literals carry numeric RFC 4007 zone identifiers into the host socket address. Interface names are never resolved because a name lookup would be an implicit dependency on host configuration outside Tarwin authority.
        """#)

        DocText("Policy order").docHeading(1).tocID("policy-order")

        DocText(#"""
        Rules are evaluated first, in order, and the first match wins. Only then do signed entitlements apply: client for outbound flows and their replies, server for non-loopback listening and non-loopback peers, and local for link-local plus multicast discovery. Unknown applications are denied. Limited broadcast is implied by no entitlement and requires an explicit allow rule. Directed broadcast is not guessed from a host interface because the broker does not own interface-prefix state.
        """#)

        DocText(#"""
        UDP reply authority is narrow. Only a datagram the host actually accepted for emission creates authority for a reply from that peer; a blocked or failed send does not. A denied inbound datagram is dropped before the application sees it. For multicast discovery, destination packet information is evidence: a unicast source can answer into an authorized multicast destination, and the destination evidence distinguishes that flow from ordinary unicast reception.
        """#)

        DocText("Endpoint operations").docHeading(1).tocID("endpoint-operations")

        DocText(#"""
        TCP connect can carry the endpoint's pre-connect local bind. That bind fixes the source tuple but admits no peer by itself, so it remains client authority rather than becoming listen authority. UDP has the same composition distinction: `connectDatagram` fixes one peer with endpointConnect semantics. Plain vector send then uses that association, explicit sendTo of the same peer is accepted as the same operation, and sendTo of another peer is refused instead of silently weakening the association. The host connected socket filters input to the peer, so even a non-loopback local bind does not become unsolicited server authority.
        """#)

        DocText(#"""
        Scatter/gather is endpoint ABI rather than a copying convenience. A stream send's vector list is one write and a datagram send's vector list is exactly one datagram across odd vector boundaries; receive uses the matching ordered scatter fill. The broker does not concatenate vectored datagrams in order to send them. Datagram batches are an ordered prefix of independent messages even on hosts without a batch syscall: every entry keeps its own destination, source, scatter list and transferred count, and spare receive capacity is never filled by a following datagram. EndpointInfo is maintained beside those operations: stream and datagram payload accepted for emission and payload delivered to the application are counted independently for each endpoint, while listeners remain listening endpoints rather than aggregating the byte state of children they have not yet accepted.
        """#)

        DocText("Endpoint options").docHeading(1).tocID("endpoint-options")

        DocText(#"""
        The hosted broker mirrors socket-visible Tarwin endpoint options directly on the backing socket. NoDelay begins false, matching the native stack's small-write avoidance, and setting it writes TCP_NODELAY. KeepAlive writes SO_KEEPALIVE, while idle, interval and count remain independent probe-timing knobs so disabling probes does not erase their configuration. HopLimit writes IP_TTL or IPV6_UNICAST_HOPS according to the endpoint family. TypeOfService writes the six DSCP bits of IP_TOS or IPV6_TCLASS while preserving the two ECN bits, which belong to congestion machinery rather than socket policy. These are mechanism settings, never authority: policy still decides whether the endpoint and flow may exist.
        """#)

        DocText(#"""
        Multicast membership is endpoint-local and policy-mediated. Joining a group is listen authority; a denied join never reaches the host membership option. Joining a held membership and leaving an absent membership are idempotent. Interface selection is numeric. IPv4 multicast is exactly 224/4, IPv6 multicast is ff00::/8, and only 255.255.255.255 is limited broadcast. MulticastTtl includes zero as a valid hop limit, MulticastLoop controls sender-copy loopback, and the hosted output-interface selection uses the host's numeric interface index without resolving names.
        """#)

        DocText("Memory and readiness").docHeading(1).tocID("memory-and-readiness")

        DocText(#"""
        Datagram receive uses fixed inline ancillary-data room rather than allocating control storage per packet. Vector tables are temporary call-scoped storage, so scatter/gather does not concatenate payloads or retain endpoint-owned copies. The endpoint exposes its descriptor solely so tarwind's event queue can register readiness; all protocol and policy operations remain broker calls. Accepted sockets enter the same per-application endpoint accounting as explicitly created sockets, and closing an endpoint releases exactly one reservation.
        """#)

        DocText("Native worker boundary").docHeading(1).tocID("native-worker-boundary")

        DocText(#"""
        The hosted kernel also composes the native `NetWorker` endpoint surface on a single loopback generation. That composition proves object registration, endpoint calls, completion posting, signal notification and serialized pump passes. Because no real driver bridge exists, egress is reinjected only as loopback evidence; the worker must not fabricate external reachability. External traffic remains the BSD-backed broker path until a hosted network device supplies a transmit and receive bridge with the same epoch, offload and pacing contracts as a hardware driver.
        """#)

        DocText(#"""
        This boundary explains apparently duplicate implementations. The BSD broker is intentionally small and host-backed; it does not implement Tarwin TCP. The native worker implements Tarwin TCP, UDP, IPv6, multipath, filtering and tunnels but cannot transmit externally without a device. Correct hosted composition keeps both truths explicit rather than letting one silently masquerade as the other.
        """#)

        DocText("Remaining hosted gaps").docHeading(1).tocID("remaining-hosted-gaps")

        DocText(#"""
        The principal gaps are composition integration rather than host socket mechanics. The BSD broker now carries application identity and the creating thread's immutable Background attribution through stream, listener, datagram and accepted-child endpoints, matching the native worker's ownership facts at its own boundary. The hosted kernel context still must supply complete application and Background attribution to native endpoint calls, and the stack still needs raw and VPN entitlement mapping, endpoint ring-backend registration and a production network-service routing/QoS layer. Zero-copy transmission is unavailable while the hosted context cannot pin transmit memory. Receive buffers are posted per operation rather than registered in advance as a stack-owned ring. These gaps belong to the same memory and ownership migration as the native kernel profile: they are not reasons to weaken policy or invent external connectivity.
        """#)
    }
}
