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
        Endpoint families are exact. Ordinary IPv6 sockets are explicitly IPv6-only on every host so behavior does not depend on a host dual-stack default. An unscoped IPv4-mapped IPv6 peer of an ordinary endpoint is normalized to the IPv4 transport it names. A creation-time dual-stack IPv6 endpoint is different: the broker clears the host IPv6-only bit before bind or connect, keeps IPv4 peers in IPv4-mapped endpoint-surface spelling, and judges policy against the IPv4 wire flow. Scoped IPv6 literals carry numeric RFC 4007 zone identifiers into the host socket address; a mapped tuple has no zone because it names IPv4 wire state. Interface names are never resolved because a name lookup would be an implicit dependency on host configuration outside Tarwin authority.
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
        The hosted broker mirrors socket-visible Tarwin endpoint options directly on the backing socket. NoDelay begins false, matching the native stack's small-write avoidance, and setting it writes TCP_NODELAY. KeepAlive writes SO_KEEPALIVE, while idle, interval and count remain independent probe-timing knobs so disabling probes does not erase their configuration. Linger is a stream close deadline in seconds: zero deliberately disables SO_LINGER because Tarwin zero is graceful background close rather than an immediate reset, while a positive deadline maps to the host mechanism exactly. Datagram ReceiveBuffer and SendBuffer are payload-budget options over SO_RCVBUF and SO_SNDBUF; Linux's doubled skb-accounting readback is normalized away, mutation verifies exact effective budget, and host clamping restores the previous value then fails closed rather than misreporting memory geometry. HopLimit writes IP_TTL or IPV6_UNICAST_HOPS according to the endpoint family. TypeOfService writes the six DSCP bits of IP_TOS or IPV6_TCLASS while preserving the two ECN bits, which belong to congestion machinery rather than socket policy. ReceiveTimestamps enables host ancillary timestamp generation rather than substituting broker-read time. These are mechanism settings, never authority: policy still decides whether the endpoint and flow may exist.
        """#)

        DocText(#"""
        Broadcast has two independent decisions, matching the native endpoint surface. The host socket carries SO_BROADCAST as internal mechanism, but the Tarwin endpoint's Broadcast bit begins off and limited-broadcast emission is refused before policy evaluation or transmission. Enabling the endpoint bit still does not create network authority: an explicit policy allow is required because no entitlement implies limited broadcast. Connected datagram emission checks the same endpoint bit, so endpointConnect cannot bypass it. IPv6 endpoints can carry the bit as endpoint state but have no limited-broadcast destination form; multicast is never broadcast.
        """#)

        DocText(#"""
        ReuseAddress is creation lifecycle, not a retrofit. Unconnected and connected datagram creation expose the bit before their bind; overlapping datagram tuples may share a port only when both endpoints carry it, matching the native worker's wildcard-overlap ownership rule. BSD and Linux split the host mechanism into SO_REUSEADDR and SO_REUSEPORT, so the broker applies the pair as one implementation of the single Tarwin bit rather than exposing host-specific halves. The broker deliberately does not expose a post-bind mutation because host socket semantics cannot reconstruct whether the bit participated in the original admission decision. TCP listeners keep the strict native rule and never merge backlog ownership through reuse; the listener socket's SO_REUSEADDR is only host mechanism for rebinding a closed tuple whose TCP time-wait state outlived endpoint ownership, not permission for simultaneous listeners. Tuple admission is broker state, not accidental host ordering: fixed-port listener and datagram bindings reserve port-indexed exact and wildcard claims before the host bind, while a port-zero bind is serialized only long enough to read back and reserve the concrete tuple the host selected. Tarwin owns `(local, port)` tuples in one namespace rather than inheriting the host's independent TCP and UDP port spaces, so a stream listener and datagram binding on the same tuple conflict exactly as the native worker's claim table decides. A dual-stack wildcard or explicitly mapped IPv6 binding reserves its IPv4 wire shadow in the same atomic decision, so an IPv4-first bind followed by a dual bind conflicts exactly as the reverse order does, and closing the endpoint releases both claims.
        """#)

        DocText(#"""
        Multicast membership is endpoint-local and policy-mediated. Joining a group is listen authority; a denied join never reaches the host membership option. Joining a held membership and leaving an absent membership are idempotent. Interface selection is numeric. IPv4 multicast is exactly 224/4, IPv6 multicast is ff00::/8, and only 255.255.255.255 is limited broadcast. On a dual-stack endpoint the mapped spelling names the IPv4 group itself; it is endpoint surface syntax, not an IPv6 multicast group. Where a host kernel cannot join IPv4 multicast through an AF_INET6 socket the host error is allowed to fail closed and no membership is recorded; the broker never claims delivery it cannot arrange. MulticastTtl includes zero as a valid hop limit, MulticastLoop controls sender-copy loopback, and the hosted output-interface selection uses the host's numeric interface index without resolving names. BindToInterface uses the same numeric-interface discipline for ordinary endpoint egress: zero clears the constraint and no interface-name lookup exists in the broker. TcpUserTimeout maps to Linux TCP_USER_TIMEOUT; Darwin lacks an exact mechanism, so the broker fails closed with ENOPROTOOPT instead of pretending a different retransmission policy is the Tarwin option.
        """#)

        DocText("Memory and readiness").docHeading(1).tocID("memory-and-readiness")

        DocText(#"""
        Datagram receive uses fixed inline ancillary-data room rather than allocating control storage per packet. The control parser walks every well-formed message because destination packet information and timestamps may arrive together in either order. Detailed datagram receives expose the local destination address, host truncation bit and receive timestamp; batch entries carry the same facts without merging message boundaries. Stream reception also uses recvmsg and exposes host timestamp evidence when the platform generates it. Darwin currently accepts the timestamp option for streams but emits no stream timestamp control message, so nil is exact evidence of absence rather than a fabricated broker-read timestamp. Vector tables are temporary call-scoped storage, so scatter/gather does not concatenate payloads or retain endpoint-owned copies. The endpoint exposes its descriptor solely so tarwind's event queue can register readiness; all protocol and policy operations remain broker calls. Accepted sockets enter the same per-application endpoint accounting as explicitly created sockets, and closing an endpoint releases exactly one reservation.
        """#)

        DocText("Native worker boundary").docHeading(1).tocID("native-worker-boundary")

        DocText(#"""
        The hosted kernel also composes the native `NetWorker` endpoint surface on a single loopback generation. That composition proves object registration, endpoint calls, completion posting, signal notification and serialized pump passes. Hosted ownership is already migrating to the kernel shape rather than parallel hosted algorithms: the worker's TCP Fast Open client-cookie cache is the fixed exact-key `TcpFastOpenCookieTable` over one measured allocation, loopback frames wait in the fixed `LoopbackQueue`, interface-source inventory is an `InterfaceAddressList` fixed at the registration or worker generation's memory limit, endpoint-object bindings occupy an `EndpointBindingTable` fixed at the worker's explicit endpoint limit, endpoint creation metadata occupies a same-capacity `EndpointMetadataTable`, readiness ownership resolves through fixed connection, session and listener `EndpointReverseTable` indexes rather than endpoint scans or dictionaries, dual-stack primary/shadow listener associations use the same exact fixed indexes, IPv4 shadow port claims are scalar fixed records rather than dictionary-owned byte arrays, primary local tuple ownership is the same scalar exact-key form rather than per-endpoint array storage, and transport port ownership is fixed exact scalar tuple memory with width+port reverse indexes, intrusive holder chains and bounded ReuseAddress membership rather than dictionaries of sets, and small endpoint option state is one same-capacity exact-key record carrying TCP pre-handshake choices, KeepAlive parameters, broadcast, emission marks, timestamps, linger, interface constraint, buffer choices and receive-error state without dictionaries or retained interface-name arrays. Pump ownership has begun the same migration below the worker: listener objects occupy fixed aligned owner slots keyed by exact id rather than dictionary-owned reference boxes, and Background membership of connections and listeners is one fixed exact-key image bounded by their object populations. Because no real driver bridge exists, egress is reinjected only as loopback evidence; the worker must not fabricate external reachability. Reinjection backpressure leaves a frame in the loopback fair queue rather than dropping it or growing memory. External traffic remains the BSD-backed broker path until a hosted network device supplies a transmit and receive bridge with the same epoch, offload and pacing contracts as a hardware driver.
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
