import DocKit

/// Protocol behavior and conformance surface of Tarwin TCP, UDP, IPv4,
/// IPv6, ICMP and Multipath TCP.
@DocPage(title: "Tarwin transport protocols", path: "tarwin/net/transport")
enum TarwinNetTransportGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin implements transport protocols as wire-exact state machines rather than as host-socket emulations. The conformance unit is observable behavior: bytes accepted or rejected, acknowledgments and resets emitted, retransmission deadlines, sequence and window arithmetic, congestion feedback, multicast reports, neighbor exchanges and endpoint state transitions. Tests use deterministic wire fixtures and parity expectations; they do not assert incidental constants.
        """#)

        DocText("TCP").docHeading(1).tocID("tcp")

        DocText(#"""
        TCP implements the RFC 9293 state machine with timestamps, window scaling, selective acknowledgments, retransmission and loss recovery, RACK-TLP, zero-window persistence, keep-alive, user timeout, sender and receiver silly-window avoidance, delayed acknowledgments and urgent pointers as ordinary in-stream sequence space. SYN data and TCP Fast Open are wire-visible, including passive promotion, active fallback, cookie validation and exact handling of accepted and unaccepted SYN payload.
        """#)

        DocText(#"""
        BBR is the default congestion-control law in composed endpoints. CUBIC and Prague remain selectable mechanism laws, with accurate ECN and L4S machinery attached where negotiated. Congestion control is not only a window calculation: its rate is synchronized into the pump's pacer, so the wire departure time of each segment is part of transport behavior. Loopback uses the same queueing discipline, avoiding a fast path whose ordering would diverge from a real interface.
        """#)

        DocText(#"""
        Sequence-number generation in worker composition uses a clock plus an HMAC-SHA256 tuple offset keyed by composition entropy. Lower-level connection construction still accepts an explicit initial sequence number because deterministic protocol tests and specialized composition need exact control. Quiet-time policy across worker generations remains a composition concern rather than a hidden mechanism default.
        """#)

        DocText("UDP and datagrams").docHeading(1).tocID("udp")

        DocText(#"""
        UDP endpoints bind exact address-family tuples, support connected default peers, batch sends and receives, multicast membership, broadcast authorization, hop limits, DSCP marking, packet transmit times, receive timestamps and error reporting. Wildcard addresses are input wildcards, never evidence of an output source: output source selection uses assigned interface inventory and fails closed when none exists. In worker composition that inventory is fixed `InterfaceAddressList` memory rather than an unbounded array; replacement beyond the generation's limit is refused atomically. IPv4 source choice preserves exact loopback, link-local and preferred-inventory discipline, while IPv6 source choice applies the RFC 6724 pairwise rules across the interface inventory, including deprecation, outgoing-interface, temporary-address and longest-prefix ordering.
        """#)

        DocText(#"""
        Segmentation and receive coalescing are generation-local offload contracts. Software fallback for a segmentation request emits independent wire-valid datagrams bounded by the selected MTU. Hardware segmentation carries exact segment metadata in one transmit record. Receive trains are split only when the interface generation negotiated UDP segmentation receive offload. TCP receive coalescing is different: a validated coalesced train is processed once as the single transport segment it represents, not split into invented independent segments.
        """#)

        DocText("IPv4, IPv6 and ICMP").docHeading(1).tocID("ip-and-icmp")

        DocText(#"""
        IPv4 and IPv6 share checksum, reassembly and routing mechanisms without erasing their protocol differences. IPv6 extension chains are validated in order, fragment reassembly is bounded and keyed, parameter-problem reports carry exact extension evidence, and hop-limit zero is routing evidence rather than a host input. IPv4 checksum and header-length validation occur before any field is trusted.
        """#)

        DocText(#"""
        Neighbor discovery implements ARP and IPv6 neighbor discovery with stale, delay, probe and failed states. Forward progress refreshes reachability; failed unicast probes remove mappings. Router solicitation is a bounded runtime-owned exchange rather than a retransmission loop vulnerable to wire backpressure. Stable opaque identifiers generate addresses, with temporary addresses beside them and replacement before preferred lifetime expiry. Composition supplies the secret and random seed.
        """#)

        DocText(#"""
        ICMP and ICMPv6 errors are decoded from the wire and demultiplexed by their embedded tuple. TCP uses them for path-MTU reduction and hardens suitable SYN-SENT unreachables into connect failure. UDP records fatal or extended errors for endpoint error reporting. Echo requests receive paced replies under anti-smurf restrictions, unclaimed TCP input can generate resets, and UDP port-unreachable generation is wired. ICMP errors never answer multicast or broadcast destinations.
        """#)

        DocText(#"""
        RFC 6724 source and destination selection are shared policy-table consumers. `IPv6AddressPolicyTable` is fixed configuration memory whose rows are canonical prefixes sorted longest-first; replacement, removal and move are atomic at whole-row granularity, and absent custom rows fall back to the RFC default table rather than silently dropping default policy. Source selection applies the RFC's same-address, appropriate-scope, deprecation, mobility, outgoing-interface, next-hop-prefix, label, temporary-address and longest-prefix rules. Destination selection orders usable destination/source pairs through matching scope, source deprecation, mobility, matching label, destination precedence, native transport, smaller destination scope, longest prefix and stable input order. IPv4 candidates participate in mapped spelling exactly as the RFC requires; interface or transition-mechanism facts are supplied by composition because they are not inferable from the address bytes.
        """#)

        DocText("Multicast").docHeading(1).tocID("multicast")

        DocText(#"""
        Multicast listening is an IGMPv3 and MLDv2 host implementation with older-version compatibility behavior. Messages carry Router Alert, and queries are validated for checksum, hop limit, Router Alert and link-local source where required before changing state. Endpoint joins and leaves drive host state through the worker. Because the endpoint surface exposes any-source joins only, records are the corresponding empty-source-list forms; source-filtered multicast routing and querier election are outside this host endpoint scope.
        """#)

        DocText("Multipath TCP").docHeading(1).tocID("multipath-tcp")

        DocText(#"""
        Multipath TCP v1 is a session layer above ordinary TCP subflows. MP_CAPABLE negotiation can fall back silently to plain TCP. MP_JOIN validates HMAC in both directions, uses single-use session-scoped nonces, reserves stable address identifiers and rejects collisions or invalid proofs with retryable MPTCP-specific resets. Address withdrawal arms validation probes and closes only paths that are truly dead; fresh peer activity cancels closure.
        """#)

        DocText(#"""
        The data plane maps connection-level sequence numbers onto subflow sequence numbers with immutable published DSS mappings. Retransmissions can rebind, a backpressured unpublished mapping can shorten and return its tail, checksum failure drives MP_FAIL or subflow closure as required, and infinite-mapping fallback is irreversible. Scheduler decisions honor coupled congestion windows and backup priority. Fast close terminates the endpoint and emits the required resets on remaining subflows.
        """#)

        DocText(#"""
        The pipe's state is fixed-memory mechanism state: readable bytes, reassembly bytes, scheduler chunks, per-subflow integrity and facts, control events, address echoes and session records all occupy storage fixed at pipe creation. Full memory is explicit backpressure. `MpPipeLayout` supplies that whole-pipe owner image, and `MpPipe` itself is in the kernel-profile compiled set. Embedded composition supplies the image directly; the pipe has no hosted memory-owner field or allocating constructor there. The hosted pump keeps the same ownership shape explicitly in its session box. Subflow service consumes control options as fixed inline bodies rather than array scratch, inbound mappings feed the receive plane directly from the subflow receive ring, and Fast Open adoption moves an unacknowledged SYN suffix from fixed TCP flight storage into the send ring as a two-piece atomic write when the source wraps. Session records are traversed as typed fixed tuples; array, set and collection renderings live in `MpPipeHosted.swift` as compatibility adapters. The pipe-adjacent pump indexes are fixed memory as well: NET-141 owns connection/session binding and adoption facts, NET-142 owns listener chains and NET-144 owns the listener objects those chains name. The remaining kernel-memory boundary is session object ownership plus the wider worker owner graph, not pipe protocol state.
        """#)

        DocText("Evidence limits").docHeading(1).tocID("evidence-limits")

        DocText(#"""
        Host deterministic tests prove mechanism behavior and wire parity, not physical NIC interoperability. Offload paths still require validation against real multi-offload hardware. The loopback round-trip performance target is unmeasured on reference hardware. Importing the unmodified upstream packetdrill corpus remains conformance work even though the packetdrill-notation harness already covers open, close, loss recovery, SACK, timestamps, zero-window probes and ECN markings.
        """#)
    }
}
