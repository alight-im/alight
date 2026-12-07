import DocKit

/// Package-owned adversarial validation audit for the Tarwin networking stack.
///
/// Converted from `tessera-packages/tarwin/tarwin-net/AUDIT.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.

@DocPage(title: "tarwin-net adversarial audit vs Tarwin.md §21 and LibTessera.md §15", path: "tarwin/validation/net-adversarial-audit")
enum TarwinNetAuditValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Originally audited at workspace seq 432, suite 186/186; adversarially
        re-swept through workspace seq 923, suite 567/567. Verdicts are against the
        spec text; "gap" means absent or partial in tarwin-net, "boundary" means a
        deliberately documented mechanism/composition split. Ordered by severity
        within each section.
        """#)

        DocText("§21.1 Stack").docHeading(1).tocID("21-1-stack")

        DocText("Real divergences from the spec text").docHeading(2).tocID("real-divergences-from-the-spec-text")

        DocMarkdown(#"""
        1. ~~ICMP wire integration incomplete~~ FIXED. `NetPump.input` decodes
           ICMP/ICMPv6 errors from the wire and feeds `inputIcmpError`:
           embedded-tuple demux applies PMTUD, hardens SYN-SENT unreachables into
           connect failure, and records UDP fatal or extended errors. Generation is
           wired for UDP port-unreachable, TCP reset generation answers unclaimed
           TCP input, echo requests receive paced replies subject to the anti-smurf
           rules, RFC 8200 Parameter Problems carry exact extension evidence, and
           system-only Raw/ICMP copy-tap endpoint objects exist. The kernel ping
           client/service surface emits paced requests, validates replies and sweeps
           bounded timeouts through NetPump/NetWorker.
        2. ~~Urgent data~~ FIXED this pass, pending spec confirmation of the
           semantic: RFC 9293 urgent-pointer processing with in-stream delivery (the
           only consistent reading — LibTessera §15 exposes no out-of-band surface).
           Urgent-marked bytes are ordinary sequence space end to end; previously
           they were silently dropped at two independent masks, losing stream data.
           Sender-side urgent marking has no §15 surface and does not exist.
        3. ~~TCP keepalive not wired to options~~ FIXED. The §15 KeepAlive,
           KeepAliveIdle, KeepAliveInterval and KeepAliveCount options compose into
           `TcpConnection.keepalive` with socket units and persistent parameter
           state; readback is symmetric and boundary-tested.
        4. ~~BBRv3 is not the default congestion control~~ FIXED. `TcpConnection`,
           `TcpListener` and worker listener composition default to `.bbr`; cubic
           and Prague remain selectable mechanism laws. BBR receives per-ACK rate
           samples, loss and timeout signals, produces pacing rate and congestion
           window, and NetPump feeds that rate into departure-time pacing.

        Ordinary active and passive worker TCP opens use a four-microsecond clock
        plus an HMAC-SHA256 tuple offset keyed from the worker's injected entropy,
        replacing predictable koid-derived active sequence numbers. Lower-level
        connection and join APIs still require their callers to supply an ISS;
        quiet-time policy across worker generations remains a composition concern.
        Receiver silly-window-syndrome avoidance is now wire-visible: small reads
        withhold right-edge growth until the RFC 9293 MSS-or-half-buffer increment.
        Nagle small-segment avoidance is wired end to end: ordinary endpoint writes
        become kernel-owned output and emit only whole effective-MSS flights while
        payload is unacknowledged, while exact one-shot MPTCP writes treat the same
        refusal as retryable scheduler backpressure. RFC 1122 delayed acknowledgments
        are wired through the worker composition: a lone contiguous segment waits for
        a bounded deadline, the second segment is acknowledged immediately, loss or
        window events bypass the delay, and reverse-path data piggybacks it. Sender
        SWS avoidance is now separate wire-visible state: exact usable-window
        arithmetic, full-segment and half-Max(SND.WND) admission, a latched bounded
        override timeout, and TCP_NODELAY removal of only the RFC's bracketed Nagle
        conditions are implemented and regression-tested.
        """#)

        DocText("Boundaries that stand (documented, deliberate)").docHeading(2).tocID("boundaries-that-stand-documented-deliberate")

        DocMarkdown(#"""
        5. Neighbor discovery now has RFC 4861-style unreachability detection:
           stale mappings remain usable through delay, unicast probes are bounded,
           failures remove the entry and upper-layer forward progress refreshes an
           existing mapping. Router solicitation scheduling is runtime-owned:
           activation starts a bounded three-transmission exchange, wire
           backpressure cannot spin it, and a valid advertisement ends it.
           Addresses are made from stable opaque identifiers (RFC 7217) with a
           temporary address beside each (RFC 8981), replaced before it stops
           being preferred; a refused address is retried a fixed number of times
           (decision NET-032). Remaining boundaries are that the composition
           supplies the secret and the random seed (`OpaqueAddressIdentifiers`,
           decision NET-051), and deliberately restrictive unsolicited-cache update
           policy. Interface inventory now carries the temporary bit and source
           selection applies it (decision NET-098).
        6. Multicast listening is an IGMPv3 (RFC 3376) and MLDv2 (RFC 3810) host
           with the older-version compatibility modes (decision NET-031): every
           message carries Router Alert, queries are checked (checksum, hop limit,
           Router Alert and link-local source for MLD) before they change state,
           and an MLD query is read behind its Hop-by-Hop header. Endpoint joins
           and leaves drive the state through the worker (decision NET-028).
           Remaining boundaries: endpoints join any-source only (LibTessera §15
           has no source-filter option), so every record is EXCLUDE of nothing or
           INCLUDE of nothing; no querier election and
           no multicast routing, which belong to a router.
        7. UDP GSO/GRO is integrated at the worker and ring metadata level:
           software fallback emits independently valid MTU-sized segments,
           segmentation-capable interfaces carry one merged TX frame with exact
           segment metadata, and reported coalesced receive trains are re-headed and
           demuxed only when the interface generation negotiated UDP segmentation
           receive offload. A coalesced TCP train (`TcpReceiveCoalescing.swift`,
           decision NET-035) needs negotiated receive coalescing and the driver's
           checksum report, and is processed once as the single segment it stands
           for. Remaining work is validation against real multi-offload
           NICs, not first composition.
        8. MPTCP v1: composed through the session layer. MP_CAPABLE negotiates on
           active and passive opens with silent fallback; the DSS data plane runs
           on the first subflow with table-driven mappings (retransmissions
           rebind), SYN-relative subflow sequence numbers, DATA_FIN lifecycle,
           and windowed 32/64-bit expansion. Standalone DATA_FIN uses subflow
           sequence zero in both the wire mapping and its checksum, and invalid
           nonzero standalone mappings are rejected. The MP_CAPABLE SYN occupies the
           initial data sequence position. A one-segment initial MP_CAPABLE data
           mapping is validated and transferred during passive session adoption;
           its Data ACK is emitted at promotion and retried after egress rejection.
           The initiator repeats MP_CAPABLE with the initial subflow's first data
           when it carries the initial DSN, until a valid Data ACK confirms it,
           including TCP retransmission and DATA_FIN separation. New outgoing
           subflows wait for a valid DSS on the initial path, and an unconfirmed
           initial mapping stays on that path even under publication backpressure.
           TCP Fast Open adoption preserves the accepted prefix outside DSS space
           and maps an unaccepted SYN suffix as the first session flight. Empty-stream
           close confirmation, mapping-spanning input, large TFO suffix segmentation
           and early server TFO output are implemented and regression-tested. MP_JOIN
           handshakes validate HMAC both directions on active and passive sides;
           a missing or invalid active SYN/ACK proof schedules a retryable
           MPTCP-specific RST. Active joins wait for confirmation and retransmit
           the third ACK; passive joins respond again to valid repeated proofs.
           Passive rejection sends retryable MP_TCPRSTs for unknown tokens,
           disabled joins, invalid proofs, and premature third-ACK data.
           `MpSession`/`MpSessionRegistry` correlate tokens to keys. `MpScheduler`
           binds the send plane to subflows with scheduler-assigned nonlinear
           mappings verified on wire, RFC 6356 LIA coupled windows driving
           window-aware subflow selection, and MP_PRIO backup enforcement.
           MP_TCPRST and the subtype 3–7 control surface (ADD_ADDR HMAC,
           REMOVE_ADDR, MP_PRIO, MP_FAIL, MP_FASTCLOSE) emit and drain. Pump-level
           session wiring now exists: capable first subflows adopt sessions,
           endpoint writes move through the scheduler, joined subflows attach, and
           session counters are endpoint-surface totals. The worker enables
           automatic adoption, refreshes endpoint bindings before operations, and
           immediately services accepted session writes and closes. Ordinary TCP
           endpoints now offer or answer MP_CAPABLE with fresh worker entropy and
           fall back to plain TCP for peers without it. Explicit active keys are
           composition entropy rather than uniqueness proofs: a receiver-token
           collision redraws through the same bounded replacement budget as passive
           keys, with ordinary TCP only when no alternative exists. Passive MP_JOIN
           resolves live session tokens, refuses collisions, and attaches without
           creating a second accepted endpoint; a session lost during the handshake
           gets a retryable reset. Worker-managed MP_JOIN handshakes use session-scoped,
           single-use PRF nonces on both sides and stable source-address IDs;
           the initial address has ID zero, ADD_ADDR uses the same local bindings,
           and exhaustion rejects new addresses. IDs remain reserved after
           REMOVE_ADDR; peer address-ID withdrawal now arms path-validation probes,
           cancels closure on fresh peer activity and closes truly dead paths.
           Lower-level listeners with custom join policy must supply their
           own nonce and address-ID discipline. A backpressured
           mapping arms a retry deadline; if its unpublished slice no longer fits
           the window or MSS, the scheduler shortens it and returns the tail and
           DATA_FIN for later assignment. DSS option space is reserved inside the
           path MTU. When a zero
           window blocks unscheduled session data, one mapped byte enters TCP's
           persist machinery and is retransmitted until the window opens. A published
           multi-byte mapping keeps its immutable DSS length while the probe carries
           only the first byte, and unpublished mappings resegment to the smaller
           writable allowance. Joined subflows inherit the MP_CAPABLE checksum decision in both
           directions. Multi-subflow checksum
           failure now closes the affected subflow with a TCP RST carrying MP_FAIL
           at the exact failing DSN. A checksum failure stops further payload on
           that subflow and discards buffered connection-level data from the failed
           DSN onward. Missing or unexpected mapping checksums cause a retryable
           MPTCP-specific TCP reset and reinjection on surviving subflows.
           Mapping-spanning checksum input is reassembled in subflow sequence
           order, including out-of-order fragments, before validation.
           A valid inbound MP_FASTCLOSE terminates the endpoint and schedules
           retryable TCP resets on the remaining subflows; outbound fast close uses
           option R with a retryable MP_FASTCLOSE RST on each active subflow.
           Pending session control output arms a retry deadline when egress is full.
           A sole subflow requests checksum fallback with an MP_FAIL ACK carrying
           the exact failing DSN, retransmits it with backoff until the reverse
           MP_FAIL arrives, answers unsolicited peer MP_FAIL in reverse, and completes
           the connection-wide infinite-mapping fallback exchange. An unconfirmed joined subflow, or initial subflow
           after any join, whose data is acknowledged without DSS is removed from
           scheduling and closed with a retryable middlebox-interference MP_TCPRST.
        9. ~~AccECN feedback freshness~~ FIXED. RACK-TLP is integrated, and
           RFC 7323 timestamp echoes distinguish fresh duplicate acknowledgments
           before Prague consumes CE feedback; superseded duplicates conservatively
           do not shrink alpha.
        10. ~~No SYN-data / TCP Fast Open~~ FIXED. RFC 7413 wire handling,
            passive and active promotion/fallback behavior, composition-owned key
            rotation, exact remote cookie caching, endpoint option 20 and
            pre-handshake mutation rules are implemented and tested. A deterministic
            packetdrill-notation harness now covers core open/close, loss recovery,
            SACK, timestamps, zero-window probes and AccECN/L4S wire markings;
            importing the unmodified upstream corpus remains future conformance work.
            Loopback now exists as a driverless
            `NetInterface` kind whose worker transmit path is the same bounded
            departure-time/fair-queue bridge shape as a ring-backed interface;
            due frames reinject in the serialized pass and future departures form
            the worker wake deadline. The ≤ 8 µs round-trip target remains
            unmeasured on reference hardware.

        RFC 6724 mechanism and per-interface composition evidence:
        `IPv6AddressPolicyTable` is fixed-memory composable policy configuration,
        with exact-prefix replacement, removal, move and longest-prefix lookup.
        The source selector consumes it as an override/fallback layer and the
        destination selector orders usable destination/source pairs through rules
        2–10, including scoped comparison, mobility reversal, custom
        precedence/labels, native-transition evidence, mapped IPv4 participation
        and stable ties. The mechanisms now live in the TarwinNet module and its
        kernel-profile compiled set, not only the separate IPv6 profile package.
        `NetWorker.sourceAddress(forRemote:at:)` applies the RFC 6724 pairwise
        rules to the fixed interface inventory for IPv6 output, including valid
        but deprecated candidates, outgoing-interface identity, RFC 8981 temporary
        preference and longest-prefix selection. Wire-order conformance tests and
        dual-stack default-policy examples live in
        `tests/TarwinNetTests/IPv6AddressSelection.swift`; worker integration
        coverage proves longest-prefix selection. Applying a custom policy table
        across a production multi-interface network service and constructing
        multi-interface destination candidate sets remain composition integration.
        """#)

        DocText("§21.2 Endpoints — zero copy").docHeading(1).tocID("21-2-endpoints-zero-copy")

        DocMarkdown(#"""
        11. **Zero-copy transmit.** Spec: "Sends of large buffers pin pages and
            transmit without copying." Vectored UDP payloads: every nonempty payload
            span is pinned in wire order and the logical concatenation is
            checksummed in place across odd vector boundaries, the kernel owns only
            the IP/UDP header, scatter DMA vectors publish by reference through
            `NetTxBridge`, and completion waits for pin release. Corked, oversize
            and non-pinning datagrams remain copy-mode by design. TCP streams
            (decision NET-029): a send span at or above
            `NetWorker.streamReferenceThreshold` is queued on the connection as a
            range of the caller's memory; every transmission and retransmission pins
            that range for one scatter packet (kernel header plus payload vectors),
            with TSO superframes when the interface segments, and the send completes
            when the peer has acknowledged every byte. Loopback, tunnel-routed and
            filtered egress, interfaces without a transmit bridge, multipath
            sessions and Fast Open data copy. A cancelled send copies what the
            stream still needs once. Not done: one retention pin for the whole send
            (each transmission pins its own range through `pinTransmit`).
        12. Receive is closer: `EndpointReceive`/`DatagramReceive` fill pinned
            scatter buffers directly, but "buffers registered in advance, which the
            network stack fills directly" implies a registered-buffer ring the stack
            completes out of order; the implementation fills only in-order
            completions of posted operations. Semantics may satisfy the spec; the
            registration model does not exist as such.
        """#)

        DocText("§21.3 Policy / LibTessera §15 surface").docHeading(1).tocID("21-3-policy-libtessera-15-surface")

        DocMarkdown(#"""
        Endpoint wildcard semantics are now corrected: the family unspecified address
        matches every same-family destination on input, is resolved from assigned
        interface inventory before output, overlaps same-family same-port ownership in
        both bind directions without scanning unrelated tuples, and fails closed when
        no usable source inventory exists. Unbound output follows the same inventory
        rule; a peer address is never wire source evidence, including in directly
        constructed worker composition. Strict listener ownership is not shared by
        ReuseAddress.

        Rule 2 (per-application interface policy) is implemented in
        `ApplicationPolicy.swift` (decision NET-027). The network service presents the
        Network resource and bars or allows an application on a worker's interface; a
        denial refuses new traffic and removes the application's existing transport
        state without emitting a packet. The syscall context supplies the caller's
        application through `callerApplication()`, which defaults to 0; a composition
        that wants per-application policy must implement it.

        13. Endpoint option coverage is now mostly wired. Implemented and
            boundary-tested: NoDelay, KeepAlive×4, datagram ReceiveBuffer/SendBuffer
            budgets, Ttl/HopLimit including live stream mutation, Broadcast, Linger,
            TcpUserTimeout, TypeOfService/DSCP including live stream mutation,
            BindToInterface, ReceiveErrorQueue, TcpFastOpen, ReuseAddress, multicast
            options and receive timestamps. Deliberate `Unsupported` results rather
            than silent no-ops remain where the backend lacks the mechanism: stream
            resizing no longer applies: ReceiveBuffer is exact pre-handshake state
            and SendBuffer dynamically bounds TCP/MPTCP payload occupancy. Deliberate
            Raw/ICMP endpoint objects are implemented as
            system-only copy taps. IPv6 TCP/UDP DualStack and pre-bind IpV6Only are
            implemented through IPv4-mapped endpoint-surface normalization, IPv4
            wire transport, cross-family port ownership, a passive TCP shadow
            listener and dual-family UDP demux.
        14. ~~UDP broadcast send absent~~ FIXED. Broadcast is a datagram-only u32
            gate; limited-broadcast egress rejects unless enabled, while multicast
            is never miscounted as broadcast.
        15. `EndpointInfo` exists in the 96-byte topic shape with state, local and
            peer tuples. Stream, datagram and multipath byte counters count accepted
            application payload and delivered application payload at their endpoint
            surface. Multipath state and tuple remain leading-subflow facts; the
            byte counters are session totals.
        16. Entitlement checks are per-operation in the syscall layer that exists
            (accept); the full client/server/local/raw matrix is composition-layer.
            VPN tunnel endpoint mechanism now exists: entitlement-gated endpoint
            activation, atomic longest-prefix selection, bounded application handoff
            preserving pacing/QoS metadata, fail-closed capture backpressure and
            decapsulated reinjection into ordinary input. The remaining VPN gap is
            syscall/ring serialization and multi-interface network-service routing
            composition, not the kernel packet mechanism. Packet-filter composition
            now exists as bounded ordered ingress/egress hook chains on the worker:
            exact contiguous interface units, pass/drop/redirect/mark verdicts,
            fail-closed redirect validation against live tunnel endpoints, preserved
            packet-mark metadata, loopback coverage and zero-copy fallback when a
            filter is attached. Probe verification, signatures, instruction budgets
            and userspace attachment policy remain section 27/composition work.
        """#)

        DocText("§21.4 Interfaces and drivers").docHeading(1).tocID("21-4-interfaces-and-drivers")

        DocMarkdown(#"""
        17. Ring-pair-per-hardware-queue exists and `RssKey` implements the
            Toeplitz hash used for queue selection. Multi-queue input composition now
            consumes the programmed key and indirection table through `RssIngress`;
            registration-based worker construction refuses hardware whose steering
            cannot be reproduced rather than collapsing it into one lane.
        18. `InterfaceOffloads` enumerates checksum, TCP segmentation, UDP
            segmentation, receive coalescing and VLAN capabilities, and loopback is
            a first-class driverless interface kind. Registration-based workers now
            consume checksum, UDP segmentation and TCP segmentation capabilities and
            carry exact offload metadata through the ring. TSO publication keeps
            MSS-granular loss state, is limited to plain-TCP first transmissions
            (including MP_CAPABLE fallback), and is software-expanded atomically when
            VPN capture needs real inner packets. VLAN is consumed by
            `EthernetLink`: a link bound to a VLAN tags its frames in the bytes, or
            with the VLAN capability names the tag in the ring entry (`vlanTag`,
            offload bit 16) for the device to insert, and on receive accepts the
            tag in the frame or the one the driver reports having removed. Every
            offload path still needs real-NIC validation.
        18a. Ethernet framing sits between the rings and the worker in
            `EthernetLink` (NET-030): destination filtering, tag handling, ARP and
            neighbor discovery through the address runtimes, next-hop choice
            (on-link prefixes, gateway, advertised routers), a bounded hold of
            packets while a next hop resolves, and padding removal.
            `NetTxBridge.drain(at:congested:link:…)` and
            `NetRxDriver.complete(queue:record:worker:link:…)` are the transmit and
            receive compositions. A packet with no route, or whose next hop never
            answers, comes back from `takeErrors()` as a destination-unreachable
            for the worker's ordinary ICMP demux. Scatter (referenced) packets use
            the same resolution through `NetTxBridge.drainScatter(at:congested:link:…)`:
            the worker retains the contiguous IP/transport header it already emitted,
            the link resolves from those bytes, and the driver receives a
            `LinkScatterFrame` — Ethernet header first, then the original DMA vectors,
            with exact checksum/segmentation/VLAN metadata. Not done: the kernel ring
            fast path must adopt that composition rather than treating a referenced IP
            train as a complete Ethernet frame, and one interface carrying several
            VLANs needs the caller to pick the link with `vlanIdentifier(ofFrame:)`.
        """#)

        DocText("§21.5 Queueing").docHeading(1).tocID("21-5-queueing")

        DocMarkdown(#"""
        19. Fair queuing per flow with virtual-time finish tags, `notBefore`
            pacing, and background-yields-on-congestion all exist and are tested.
            Congestion control now supplies departure rates: BBRv3 uses its model
            pacing rate, cubic/Prague derive window-over-SRTT rates, NetPump
            synchronizes those rates into per-connection pacers, and all connection
            emission routes through paced egress. ~~A sender could not give a
            packet's transmit time~~ FIXED (decision NET-047): send flag bit 2 on
            a datagram endpoint makes the first buffer of a message its transmit
            time, which `NetPump.sendDatagram`/`scheduleDatagram` combine with the
            flow's pacing into `notBefore`; both the referenced call path
            (`EndpointCalls.swift`) and the grant path (`DatagramSend.swift`,
            `DatagramEgress.swift`) carry it. Boundary: LibTessera's `SendFlags`
            does not name the bit yet (spec-audit open question 16).
        20. ~~QoS attribution had no source~~ FIXED (decision NET-044). An
            endpoint keeps whether the thread that created it was `Background`
            (`EndpointCallContext.callerIsBackground`, asked in `Endpoint.create`),
            and everything it sends carries the mark: datagrams, raw packets,
            stream segments, a listener's handshake replies and the streams it
            establishes, and joined multipath subflows. The transmit queue finds
            congestion itself (`InterfaceTxQueue.backlogged`: the ring refused a due
            packet) instead of being told. Boundary: a composition that does not
            implement `callerIsBackground` creates no `Background` endpoint.
        """#)

        DocText("Doc staleness found and fixed in this pass").docHeading(1).tocID("doc-staleness-found-and-fixed-in-this-pass")

        DocMarkdown(#"""
        - README claimed RACK-TLP/SACK retransmission unimplemented (integrated
          since), claimed no ECN/MPTCP (both landed), and described cubic as the
          only control law. Corrected.
        """#)

        DocText("Kernel profile (§8.2, §36; decisions AC-008, NET-036)").docHeading(1).tocID("kernel-profile-8-2-36-decisions-ac-008-net-036")

        DocMarkdown(#"""
        The kernel compiles every module as Embedded Swift with `-no-allocations`.
        TarwinNet as a whole does not pass that: it is therefore absent from the
        kernel image, which is the largest remaining gap for §21 — nothing here
        runs in a booted kernel until it closes. The conversion goes file by file
        from the leaves (NET-036); `check-kernel-profile.sh` names the files done
        and compiles them alone, allocation disabled, for the three targets.

        Converted: `ApplicationPolicy` (`NetworkAuthority`: proof that the caller
        presented the boot resource directory's Network resource, split from the
        unconverted worker surface, NET-087), `UdpErrors` (the UDP fatal,
        extended-error and path-MTU classification of ICMP errors, NET-088),
        `EthernetInput` (`EthernetFrameView`: inline link addresses, EtherType,
        tag and payload offset of one frame, read in place, NET-089),
        `EthernetRoutes` (`EthernetRouteTable`: canonical on-link prefixes,
        their declaration references and the two default gateways in the owner's
        words, longest-prefix lookup through the keyed exact-prefix index, NET-090),
        `RxCompletionRetries` (the validated receive completions still awaiting
        synchronization retry, exact queue-and-identifier pairs in a bounded keyed
        set, NET-091), `RxDriver` (the statically partitioned receive frame pool,
        ring refill, completion synchronization retry and epoch-recovery reset over
        owner-supplied lane, retry and pool storage, NET-094), `TxPins` (`TxPinTable`: what every outstanding transmit
        bridge pin names, with exact token and caller-pin indexes and the offload
        request of both copy and referenced packets, NET-092),
        `NetBytes` (packet views, addresses and the concatenated-span Internet
        checksum accumulator, NET-095), `TimerQueue` (`TimerHeap`
        in owner-supplied storage), `Sha256` (streaming digest and HMAC), `Ipv4`,
        `Ipv6Chain`, `Datagram` (UDP decode), `Rss`, `Pacing`, `AccEcn`,
        `BbrControl`, `CubicControl`, `PragueControl`, `TcpSegment` (segment and
        option parse into `TcpWireSegment`), `TcpReset`, `TcpReceiveCoalescing`
        (train restated in place), `TcpFastOpen` (option and cookies; the caller
        passes the keys), `IpHeader` (the one IP header writer and the checksum
        folding its transports share), `UdpOutput`, `RawOutput`, `RawInput`
        (`RawPacketView`: the header bounds, protocol and inline addresses of a
        whole reassembled packet, read in place, NET-086), `Icmp`,
        `IcmpGeneration`, `TcpSegmentation` (one software segment per call),
        `WordMap` (the index every converted table shares: 64-bit key to value
        words in owner-supplied storage), `MultipathTokens`
        (`MultipathTokenCounts`), `AcceptQueue` (`AcceptList`: the entries and both
        indexes in one block of owner words), `LiaControl` (`LiaCoupling` over the
        owner's `LiaPath` storage), `UdpOffload` (one segment per call; the receive
        train accumulates in the caller's writer), `FlowTable` (the connection
        table's slots, generations and keyed 4-tuple index; `ConnectionTable` keeps
        only the connections beside it), `TcpReceive` (`TcpReassembly`: stream
        reassembly in the owner's ring and run words, NET-039), `IpReassembly`
        (fragment reassembly in the owner's words: keyed datagram index, one
        record per datagram with unit bitmaps, NET-040), `Neighbors`
        (`LinkAddress`, `NeighborLink` writing ARP and neighbor-discovery frames,
        and `NeighborCache`: keyed index, deadline heap and stale list in the
        owner's words, NET-041), `RssIngress` (`RssLanes`: per-lane frame records
        taken round-robin through a bitmap of the lanes holding frames, NET-042),
        `PacketFilter` (the hook context and its scalar facts over a view of the
        frame, NET-043), `EndpointFilter` (the endpoint hook verdicts, delivery
        identity and invocation context over the same kind of packet view, NET-083),
        `Mptcp` (the MPTCP option codecs, key derivations, HMACs
        and data checksum over views and inline values, NET-046), `InterfaceTx`
        (already allocation-free since NET-045; the check now compiles the modules
        a converted file imports), `RxRing` (`InterfaceRxQueue`: released list and
        frame-id and pin indexes in the slot slab, NET-048), `MpHandshake` (the
        MP_CAPABLE and MP_JOIN machines over a writer and a view, NET-048),
        `NetInterface` (`InterfaceRegistration`, an inline value with an inline
        `InterfaceName`, and `InterfaceAddressList` in the owner's words, NET-049),
        `ApplicationPolicyTable` (which application an endpoint belongs to,
        the denied applications and the revoked endpoints, in the owner's words,
        NET-050), `RouterDiscovery` (`RouterDiscoveryTable`: routers, prefixes
        and configured addresses in the owner's words, with identifiers through
        `AddressIdentifiers` and the kernel's `OpaqueAddressIdentifiers`, NET-051)
        , `GroupMembership` (`GroupMembershipTable`: the IGMPv3/MLDv2 host state
        of one interface and family, with a keyed group index, one timer a group,
        a shared pool of queried sources and packets written into the caller's
        buffer, NET-052) and `NdRuntime` (`NeighborRuntime`: one interface's
        neighbor cache and address table driven together, with the router
        solicitation exchange held inline and every frame written into the
        owner's buffer, NET-053) and `MptcpData` (`MpSendStream` and
        `MpReceiveStream`: the MPTCP data planes over a ring and words the owner
        supplies, NET-054) and `MpScheduler` (`MpSendSchedule`: the session
        scheduler over that stream, the coupled paths and per-subflow flight
        words, NET-055) and `MpSession` (`MpSessionTable`: keys, join nonces and
        address records in the owner's words, NET-056) and `Receive`
        (`DatagramBinding`, `DatagramGroups`, `ReceivePosts`, `PeerAddress`) with
        `MessageRing` (`MessageRing`, `DirectReceiveList`, `admitMessage`: the
        messages an endpoint holds in a byte ring the owner supplies and its
        registered direct destinations in the owner's words, NET-057) and
        `DatagramEgress` (`DatagramEgressRing`, `DatagramReservation`,
        `DatagramCork`: the packets an endpoint holds for its interface, written
        through a reservation straight into a byte ring the owner supplies, and
        the fragments of a datagram still being added to, NET-058) and `Tunnel`
        (`TunnelRouteTable`: the prefixes VPN configurations select, each with the
        tunnel endpoint that owns it, replaced whole or not at all; `TunnelRing`:
        the selected packets a tunnel endpoint holds for its application, with
        their offloaded checksums finished in the held bytes, NET-061) and
        `TcpOutput` (`TcpOutputRing`: a stream's untransmitted payload, owned
        bytes in a byte ring and ranges of pinned sources in records, with the
        in-place adoption of a withdrawn source, NET-062) and `TcpFlights`
        (`TcpFlight`, `TcpFlightRing`: the segments a stream has sent and holds
        until they are acknowledged, with the sequence space outstanding counted,
        selective acknowledgments found by bisection and loss by time decided
        along a list in order of sending, NET-063) and `TcpPath` (the two ends
        of a connection as inline addresses, and the writer of its segments and
        their options at the cursor of a packet writer, with the checksum
        complete, seeded for offload or partial before referenced payload,
        NET-064) and `MpMappings` (`MpMappingRing`: the mappings a subflow has
        bound and not seen acknowledged, in order of subflow sequence number,
        found by bisection and dropped from the head, NET-065) and
        `MpSubflowEvents` (what a subflow reports to its MPTCP session, one ring
        per kind of event with its own capacity, control options held as wired,
        NET-066) and `TcpReferenceHolds` (the pinned sources a stream still
        holds, in the order given, indexed by source so a withdrawal costs the
        same however many are held, NET-067) and `TcpOptionSpace` (the forty
        bytes of a segment's options held inline while the connection puts them
        together, the MPTCP option written whole or not at all, and the checksum
        of a mapping over a payload in two pieces, NET-068) and `TcpPeerSyn`
        (`TcpOptionBytes`: an option body or a Fast Open cookie held inline;
        `TcpPeerSyn`: what a listener or a crossed open keeps of the peer's SYN,
        and the SYN/ACK that answers it written whole or not at all, with the
        options that give way when forty bytes do not hold them all, NET-071)
        and `TcpHalfOpens` (`TcpHalfOpen`: one half-open handshake as an inline
        value; `TcpHalfOpenTable`: the handshakes a listener has answered, in
        words of the owner's, found by peer through a keyed index and chained by
        expiry and by retry time, with the MPTCP tokens they reserve, NET-072),
        `ConnectionTable` (`TcpTuple` as inline addresses and the
        `TcpFlow` conversions the demultiplexing index uses; the hosted
        connection-slot owner moved to `LegacyArrayForms.swift`, NET-097) and
        `TcpJoinResets` (`TcpJoinReset`, one unsent join rejection that writes
        its own reset; `TcpJoinResetTable`, a listener's unsent rejections found
        by tuple and chained by admission, NET-073) and `NetRxLanes` (the
        `InterfaceRxQueue` objects of a multi-queue receive bridge placed in the
        owner's lane storage, with their bridge-wide pin ownership index in owner
        words, NET-078) and `TxBridge` (the copy-pool and referenced-pin transmit
        bridge over owner-supplied queue, pool, free-slot and pin storage, with no
        stored release closures, NET-093) and `EndpointRingTable` (the endpoint
        operations taken from port rings and not yet completed, one inline record each with a keyed
        ticket index and per-port chains in the owner's words, NET-079) and
        `TcpReferenceReleaseTable` (the source-release reports connections make
        and workers have not drained, one inline record each in reporting order
        with a keyed source index, NET-080) and `NetBuffers`
        (`NetScatter`: a receive operation's snapshot of pinned spans, their
        addresses and lengths in the owner's words with the fill cursor in the
        handle value, and the §15.2 peer-record writer over an inline address,
        NET-081) and `EndpointGrant` (the object-and-port-credit pair every
        asynchronous endpoint operation holds, generic over its payload with
        the hosted conformances beside their classes, NET-082), `EndpointShutdown`
        (the synchronous stream-shutdown provider over the generic
        `StreamShutdownTarget` boundary, NET-096) and `Pacing`
        (`FlowPacerTable`: rate and next-departure words for the flows the pump
        paces, keyed in owner-supplied storage, NET-084) and `TcpStates`
        (`TcpStateTable`: the pump's last rendered state of each live connection,
        keyed in owner-supplied storage, NET-085) and `Pings` (`PingTracker`: the
        outstanding ping echo requests chained in emission order with their keyed
        sequence index, and the bounded ring of completed outcomes that overwrites
        its oldest undrained entry only when the owner stops draining, NET-104) and
        `LoopbackQueue` (the fixed packet-and-byte FIFO of frames awaiting
        loopback reinjection, NET-133).
        `TcpConnection`'s receive half is the first connection member on slab
        storage (`TcpReceiveSlab`: `TcpReassembly` over memory fixed at creation,
        reformed in place when the handshake answers scaling and base; the hosted
        array-owning window remains a test bridge, NET-105). Its reference holds
        are the second (`TcpReferenceHoldSlab`: `TcpReferenceHolds` over words
        fixed at creation at the layout's own capacity, never grown; a full table
        refuses a further referenced write and the send path copies, exactly the
        backpressure the owner-supplied layout means, NET-106). Its output is the
        third (`TcpOutputSlab`: `TcpOutputRing` over bytes and range records fixed
        at creation, the bytes sized to the endpoint-standard initial send budget;
        the budget moves inside the memory through the endpoint option but never
        past it, with a larger endpoint budget refused when set rather than stored
        for connect to fail or GetOption to misreport. A referenced write finding
        every range record taken is refused before anything commits, and a
        withdrawal owing more memory than the byte ring has is refused rather than
        silently truncated — the caller resets the connection, exactly as it
        already did for unreadable memory, NET-107). Its flights are the fourth
        (`TcpFlightSlab`: `TcpFlightRing` over records and owned payload bytes
        fixed at creation, sized to the layout's 128 records and the
        endpoint-standard initial send budget. First-transmission publication is
        probed against the fixed rings before anything is emitted, so a full
        record ring commits no sequence space and is ordinary backpressure until
        acknowledgments free records; TSO batches are atomic at the same boundary,
        NET-108). Its emission scratch is the fifth (`TcpSegmentScratchSlab`:
        memory fixed at connection creation, sized from the path to the largest
        emission request the sending path can make — maximum IP/TCP header plus the
        largest of path MSS, conservative Fast Open SYN payload and segmentation
        superframe payload. It never grows, so the hosted `TcpSegmentScratch`
        array form is retired rather than merely capped, NET-109). Its multipath
        planes are the sixth and seventh (`MpMappingSlab`: the subflow's bound
        mappings over words fixed at creation at the layout's `mappingRecords`,
        128 — one per first-transmission flight record, since acknowledgments
        free mappings with the flights they rode. First transmissions probe the
        ring before committing sequence space, so a full ring is the same
        transport backpressure a full flight ring is, and a session scheduler
        that cannot assign a chunk holds it; and `MpSubflowEventSlab`: the
        subflow's reports for its session over words fixed at creation at the
        layout's `mpEventCapacity`, sized to several undrained input passes.
        Composition drains after every pass, so a full ring means the session
        has stopped reading a subflow it must treat as failed, and the refused
        fact is dropped, NET-110). The slab itself is owner-supplied end to end
        (NET-111): every slab structure attaches caller memory rather than
        allocating, the connection's primitive initializers take the slab words
        and bytes with an ownership flag and size them against
        `TcpConnectionLayout` — which grows `planeWords` for the capacity-zero
        multipath receive plane — and hosted allocation moves to
        `TcpConnectionHosted.swift`, deliberately outside the kernel-profile
        list, so the profile speaks only attaching memory. NET-112 removes the
        assertion-message candidate: no compiled kernel-profile file spells a
        string literal, and the profile checker rejects string machinery beside
        collection and class syntax. NET-113 closes the connection's conversion:
        the current toolchain's `-no-allocations` diagnostics are exact
        capture-box reports with file and line, and they named real heap traffic
        the optimizer had merely been trusted to eliminate — nested functions
        capturing mutable state in `RssKey.hash` (the sliding-window step) and
        `TcpConnection.nextDeadline` (the deadline fold). Both are capture-free
        now, `TcpConnection` is in the compiled list and the shaped-list
        machinery is retired: the whole converted set compiles allocation-free
        for all three targets. NET-114 begins the owner-graph step with
        `TcpListener`: its half-open and join-reset tables are formatted in
        owner-supplied words under owner-drawn hash keys, and the listener no
        longer makes a promoted connection. `inputPromoting` takes a nonescaping
        composition factory that creates it over memory the owner controls. Fast
        Open authority is owner policy as well: `TcpFastOpenAuthority` carries
        only the issue/valid operations over composition-owned key memory, with
        the array-keyed authority adapted in the hosted forms.
        `TcpListenerHosted.swift` preserves the hosted surface by allocating the
        exact fixed-table backlog storage and one slab per connection outside the
        profile. Refused promotion
        memory commits nothing: an ordinary handshake stays retryable, and Fast Open memory is committed before the SYN/ACK so
        a peer is never answered into a half-established connection. The compiled
        set, listener included, compiles allocation-free for all three targets.
        NET-115 places the connection objects themselves in the table's owner
        memory: `TcpConnectionObjectTable` formats one aligned object slot per
        `FlowTable` slot in caller storage, initializes a moved-in connection in
        place, moves it back out on removal and destroys live occupants at table
        teardown. The hosted `ConnectionTable` now only allocates that object
        storage and the flow-index words; the per-connection class box and slot
        array are gone. NET-116 puts the connection slabs in the same owner
        memory: each slot has a uniform word-and-byte slab laid out by
        `TcpConnectionLayout`, active and passive table creation use the slab of
        the exact slot the next insertion will take, and creation needing more
        than the slot layout is refused before table state changes. One owner
        state word per slab keeps that memory lent until the connection over it
        ends, so moving a connection out of its object slot never lets a later
        creation alias its live rings. The hosted table allocates object, slab and
        flow-index storage once at capacity, and NetPump's joined subflows and
        listener promotions and NetWorker's active opens create on those slots, so
        those paths no longer allocate a slab per connection. Direct hosted
        insertion over equivalent external owner memory remains as a test and
        transitional composition bridge. NET-117 fixes the worker's queueing
        shape ahead of its owner-graph conversion: the accept queue is sized
        once at connection-table capacity because every unaccepted promotion
        occupies one of those slots, so peer pressure cannot grow that memory
        lazily, and loopback reinjection drains through a head cursor in arrival
        order, making a burst cost the frames drained rather than the square of
        the burst as array head removal did. The hosted arrays remain hosted;
        their fixed capacity and linear work order are the invariants the later
        owner-supplied forms preserve. NET-118 removes the transmit bridge's
        parallel hosted implementation: `NetTxBridge` now supplies the queue,
        pool, free-slot and pin storage once and delegates publication, pacing,
        fair-queue dispatch, recovery and pin completion to the converted
        `TxBridge`, retaining only endpoint attribution and the hosted per-pin
        release callbacks. Scatter vector lending is explicit in the kernel
        form: the owner invokes the validation/transmission continuation while
        its vector memory is in scope rather than returning a pointer whose
        lifetime the type system cannot express. The array-based worker
        surface remains a hosted adapter over the same mechanism. The malformed
        scatter offload fixture was corrected with it: a nonzero segment size is
        valid only with a segmentation offload bit. NET-119 converts the raw/ICMP
        mailbox mechanism: `RawMailboxCore` formats its `MessageRing` in owner-
        supplied word and byte memory fixed before the mailbox exists, while the
        array endpoint object and its allocation move to `RawEndpointHosted.swift`.
        ReceiveBuffer is memory geometry as well as admission policy: a pre-bind
        value sizes the mailbox before binding, later mutation can shrink and grow
        inside that fixed memory, and a live increase beyond it is refused when
        the option is set rather than stored for admission to misreport. NET-120
        converts the UDP endpoint mailbox mechanism: `UdpMailboxCore` places the
        receive `MessageRing`, direct-receive metadata, multicast membership,
        complete-packet egress ring and cork state in owner memory fixed before
        binding. Direct fills carry only tokens inside the mechanism, with the
        owner's memory write supplied at input; buffer resizing is bounded by the
        memory geometry and configured pre-bind values size the hosted allocation.
        The class object, array tuple facade, direct-write closures and hosted
        copies move to `UdpMailboxHosted.swift` outside the profile. NET-121
        converts the Ethernet link mechanism: `EthernetLinkCore` places the keyed
        pending-next-hop index, per-hop packet queues, unreachable reports, input
        tag scratch and output framing scratch in owner memory fixed before the
        link exists. Neighbor runtimes and route storage remain owner composition
        state behind explicit access. The class facade, runtime array, allocations
        and packet copies move to `EthernetLinkHosted.swift` outside the profile.
        NET-122 opens the multipath pipe's conversion member by member, exactly as
        the connection's went: the session's ordered reassembly output is
        `MpReadableRing` over byte memory fixed at pipe creation, sized to the
        initial receive budget so wire admission is exact memory accounting.
        NET-123 converts the pipe's subflow registry: the RFC 8684 §3.7 integrity
        machines move from a growing dictionary into `MpIntegrityTable`
        (`MpSubflowStates`), fixed owner-supplied words formatted at pipe
        creation. A full table refuses a further registration before any pipe or
        scheduler state changes, and the pump refuses such a join before anything
        binds — memory geometry backpressure exactly like a full connection
        table. `MpIntegrityStore` is the intermediate hosted owner at 32 subflows.
        NET-124 removes the pipe's use of the growing scheduler wrapper. Its
        `MpSendSchedule` now runs over fixed hosted memory: one plain-stream-sized
        send byte ring, 1024 issued-mapping chunks, coupled storage for the same
        32 subflows, and a bounded early-backup index. Session SendBuffer growth
        beyond the fixed memory is refused when set; a full chunk list is
        scheduling backpressure rather than loss, and pending first-transmission
        assignments hold stable ring views instead of copying payload slices. TFO
        adoption failure rewinds its never-observed tail because value copies of
        the scheduler share the fixed memory and are no longer transactional.
        NET-125 removes the pipe's use of the growing receive-plane wrapper. Its
        `MpReceiveStream` now runs over fixed hosted memory: one creation-sized
        out-of-order byte ring and 32 run words, with first-subflow adoption
        narrowing the position-indexed window inside that memory before input
        rather than growing it lazily. Ordered output and held reassembly bytes
        are both fixed-memory occupancy under the session ReceiveBuffer; a mapping
        outside the adopted window is dropped whole for retransmission exactly as
        the lazy form's capacity made it. Neither pipe data plane now reaches a
        growing array wrapper; `MpSendPlane`, `MpReceivePlane` and `MpScheduler`
        remain hosted test bridges.
        NET-126 removes the pipe pending-service dictionary. A subflow can hold
        one first-transmission assignment consumed from the scheduler but not yet
        written whole into TCP output, so `MpPendingTable` formats exactly one
        entry per integrity-table subflow in owner-supplied words at pipe creation.
        Entries carry the mapping and installation bit rather than a copied byte
        slice or a payload pointer; each service pass reconstructs the checked
        ring view from `MpSendStream`, whose both-levels rule keeps those bytes
        lent while the assignment exists. Shortening updates the mapping in the
        same fixed entry and re-lends the shortened view, removal before failure
        reinjection is explicit, and correct pipe geometry never grows the table
        because registration capacity and pending capacity are the same bound.
        `MpPendingStore` is the intermediate hosted owner until the whole pipe
        layout exists; the checker compiles `MpPending` allocation-free for all
        three targets.
        NET-127 removes the pipe's per-subflow fact dictionaries and sets. Every
        reset obligation, MP_FAIL exchange, removal-probe machine and address-id
        association keyed by subflow moves into `MpSubflowFacts` (`MpFacts`),
        fixed owner-supplied words formatted at pipe creation beside the
        integrity registry: one entry per registrable subflow, inserted at
        registration and dropped before the id can be reused, so correct geometry
        never grows it and the bound is explicit memory rather than lazy growth.
        `MpFactsStore` is the intermediate hosted owner; the checker compiles
        `MpFacts` allocation-free for all three targets. NET-128 removes the pipe's growing control-event FIFO and ADD_ADDR echo
        queue: `MpControlQueue` and `MpAddressEchoQueue` (`MpControl`) store typed
        control events and echo obligations in fixed owner words formatted at pipe
        creation, with admission reserved before destructive input so a full
        surface leaves peer evidence in the subflow rings as composition
        backpressure rather than silent loss or reordering. NET-129 removes the
        pipe's growing session form: `MpPipe` no longer retains an `MpSession`.
        The session's keys, role, checksum decision, nonce draws, withdrawal
        history and live records freeze at pipe creation into the same
        `MpSessionTable` core over fixed owner words — four records per subflow
        the integrity registry admits, covering the subflow record and the
        target, observed and advertised history its peer identifier carries —
        held by the `MpPipeSessionStore` intermediate hosted owner. What the
        fixed memory cannot hold is refused exactly as the table specifies rather
        than lazily grown into, and the array-rendered queries stay a hosted
        reading surface over the same words. With this conversion no state the
        pipe holds per session grows behind the wire's back; `MpSession` remains
        the growing creation/test bridge in `LegacyArrayForms.swift`.

        NET-130 gives the whole pipe an owner memory image. `MpPipeLayout`
        measures one words buffer, one bytes buffer and typed coupled-path storage
        for every fixed mechanism the pipe coordinates: ordered output, send ring,
        receive ring, scheduler stream/flight/early-backup words, receive runs,
        session records, integrity registry, pending assignments, fact entries,
        control events and address echoes. The layout-taking `MpPipe` initializer
        formats all of them in those owner slices; the hosted constructor merely
        allocates the measured image in `MpPipeMemoryOwner`, so the independent
        per-mechanism store allocations are gone. Custom geometry is explicit at
        creation and a table or ring beyond it is the same protocol backpressure
        the converted mechanisms already defined. No pipe wire state depends on
        memory that grows or allocates behind the composition owner's back.
        `MpPipeLayout` itself is in the kernel-profile compiled set, so the
        measurement and slicing contract cannot regress to allocation.

        The pipe endpoint surface has since been split along the same ownership
        line. Kernel composition can append contiguous caller memory with
        `write(_: PacketBytes)`, copy ordered reassembly directly into caller
        memory with `read(upTo:into:)` or `peek(upTo:into:)`, and drain control
        facts as fixed `MpControlEvent` values with `takeControl()`. The
        array-shaped `ControlEvent` rendering, `drainControl`, and array `read` and
        `peek` conveniences are hosted adapters in `MpPipeHosted.swift` over those
        primitives. This removes the endpoint data/control surface as a reason for
        kernel composition to enter hosted forms.

        The pipe-local subflow-service surface has since crossed the same line.
        Inbound control options leave `MpSubflowEvents` as fixed inline
        `MpControlBody` values rather than writer scratch rendered into arrays;
        ADD_ADDR echoes are encoded in that inline body before entering the fixed
        echo queue. REMOVE_ADDR scans use the fixed wire identifier value and fixed
        `MpSubflowList` results rather than sets. Session attachment and duplicate
        detection consume typed `MpSubflowTuple` values and fixed table traversal;
        array/Set renderings remain only in `MpPipeHosted.swift` for the hosted API.
        The receive plane now accepts `PacketBytes`: pipe input feeds adjacent
        pieces where the subflow receive ring already holds them, so a ring wrap is
        a split view rather than a copied payload array, and ordered emission
        appends synchronously into the fixed endpoint ring. `MpPipeReceiveHosted`
        (despite its inherited filename) is in the kernel-profile compiled set.

        NET-131 brings the pipe object itself across the boundary. In the Embedded
        shape `MpPipe` has no hosted memory-owner field and no owner-allocating
        constructor; composition supplies memory measured by `MpPipeLayout` to the
        layout-taking initializer. The hosted compatibility constructor remains
        only outside Embedded compilation for legacy direct callers and tests.
        `NetPump` now allocates the same measured image explicitly and retains it
        in `SessionBox`, so even the hosted pump's production composition uses the
        kernel ownership shape rather than lifetime capture inside the mechanism
        value. The pipe-facing scheduler's collection write moved into
        `MpPipeHosted.swift` as an adapter; the mechanism accepts contiguous
        memory or a two-piece `TcpPayload`. That split write is atomic at
        sequence-range accounting and admission granularity, copies both pieces
        directly into the fixed send ring across its wrap, and is used by Fast
        Open adoption: an unacknowledged SYN suffix moves from the TCP flight's
        fixed storage without array materialization, while accepted prefix bytes
        append straight into the fixed readable ring. `MpPipe`,
        `MpPipeSchedulerHosted` (a fixed-memory file despite its inherited name)
        and the two send-plane write forms are in the kernel-profile compiled set.

        NET-132 opens the worker owner-graph conversion with the active Fast Open
        client cookie cache. `TcpFastOpenCookieTable` replaces the worker's
        dictionary plus array FIFO with owner-supplied fixed words: exact remote
        family/address/port keys in a half-full indexed table, inline cookie bytes,
        strict expiry removal and an intrusive FIFO list for update/eviction order.
        The mechanism compiles in the kernel profile with `TcpFastOpen`; hosted
        composition uses `TcpFastOpenCookieStore` only as the measured owner of its
        words. Exact-key behavior, RFC cookie-shape refusal, expiry, replacement
        ordering, eviction, oracle parity and fixed-capacity lookup scale are
        covered in `tests/TarwinNetTests/TcpFastOpenCookieTable.swift`.

        NET-133 converts loopback reinjection memory. `LoopbackQueue` is a fixed
        FIFO over the converted message-ring primitive, one packet slot plus frame
        bytes in owner memory. The oldest frame is removed only after input has
        finished reading it, so a same-pass answer cannot overwrite the frame being
        parsed. NetPump sizes the ring once at creation, NetWorker sizes it from
        the loopback fair queue's worst simultaneous frame occupancy, and a full
        ring is transmit backpressure rather than silent loss or growth. The
        mechanism compiles in the kernel profile; wrap, exact-capacity, FIFO
        oracle, move and pump-integration tests cover the behavior, while the
        existing burst benchmark now sizes fixed memory explicitly and proves the
        drain remains linear in frames drained.

        NET-134 converts the worker's interface-address inventory. NetWorker no
        longer copies registration inventory into a growing array. One
        `InterfaceAddressStore` holds an `InterfaceAddressList` fixed at the
        registration's address limit (or the mechanism bound for direct workers);
        replacement is atomic at capacity, and IPv4/IPv6 source selection,
        RFC 4443 error-source selection, RFC 8981 temporary-address preference and
        membership source selection traverse the fixed list in assignment order.
        Behavioral coverage proves over-limit replacement leaves the old inventory
        intact and that registration limits reach worker composition.

        NET-135 converts the worker's endpoint-object binding table. One
        `EndpointBindingStore` owns the measured words of an
        `EndpointBindingTable`; endpoint admission checks the configured endpoint
        limit before attribution or metadata side effects, rebinding an existing
        object never allocates new table memory, destruction uses backward-shift
        exact-key removal, endpoint-record publication visits fixed table slots,
        and hosted composition no longer grows a Swift dictionary for object
        bindings. Exact shape, oracle churn, deletion iteration, move and worker
        admission coverage live in `tests/TarwinNetTests/EndpointTable.swift`; the
        underlying exact-key scale guarantee remains covered by
        `WordMapBenchmarkTests`.

        NET-136 converts the worker's reverse endpoint attribution. Readiness and
        delivery events arrive from the pump as connection, session or listener
        identifiers but are owned by endpoint objects; those three indexes are now
        `EndpointReverseTable` exact-key tables over one fixed word allocation in
        `EndpointReverseStore`. Connection and session indexes admit at most one
        association per endpoint object; the listener index admits two because one
        dual-stack listener endpoint owns a primary IPv6 listener and its IPv4
        shadow. Rebinding removes old transport identities before publishing new
        ones, destruction uses exact-key removal, and a full index is impossible in
        correct geometry because admission is bounded by the same endpoint limit.
        Exact replacement, capacity atomicity, oracle churn, deletion independence
        and capacity-edge behavior are covered in
        `tests/TarwinNetTests/EndpointTable.swift`; the underlying fixed-probe cost
        guarantee remains `WordMapBenchmarkTests`.

        NET-137 converts endpoint creation metadata. Family, protocol,
        the creation-time dual-stack bit, creation-time Background QoS and the
        pre-bind IpV6Only override are one `EndpointMetadataTable` record per
        endpoint object in fixed owner memory,
        rather than one dictionary for metadata and another for overrides. Creation
        still publishes metadata only after endpoint admission succeeds, explicit
        pre-bind mutation preserves the absent/false distinction, destruction
        removes the record with the binding, and readback decodes the same fixed
        record. Exact round-trip, override mutation, capacity atomicity and removal
        coverage live in `tests/TarwinNetTests/EndpointTable.swift`.

        NET-138 converts dual-stack shadow ownership. Primary-to-shadow and
        shadow-to-primary listener associations are additional exact-key
        `EndpointReverseTable` indexes in the worker's fixed reverse-index memory,
        with the same doubled listener geometry as ownership attribution. IPv4
        shadow port claims are scalar `EndpointShadowPortClaimTable` records keyed
        by endpoint object: the IPv4 bytes are packed in wire order beside the port
        instead of being retained as per-endpoint arrays in a dictionary. Claim
        insertion still happens only after tuple-conflict admission, connected-tuple
        migration and destruction take the exact claim once, and capacity is the
        same endpoint admission bound. Scalar round-trip, atomic capacity refusal,
        take semantics and dictionary-oracle churn live in
        `tests/TarwinNetTests/EndpointTable.swift`; worker behavior proves shadow
        IPv4 ports and listener associations are released for reuse after endpoint
        destruction in `tests/TarwinNetTests/NetWorker.swift`.

        NET-139 converts endpoint-side primary tuple ownership. `EndpointTupleClaim`
        packs the four- or sixteen-byte network-order local address into scalar
        high/low words beside its width and port; `EndpointTupleClaimTable` holds
        one exact-key fixed record per admitted endpoint. The worker still renders
        bytes only at the boundary of the unconverted port-owner indexes, public
        readback and packet composition. Binding, bindless listen, datagram/raw
        creation and connected-tuple migration publish the same scalar record;
        destruction takes it once and releases exactly the address and port it
        names. Scalar round-trip, invalid-width refusal, capacity atomicity, take
        semantics and dictionary-oracle churn live in
        `tests/TarwinNetTests/EndpointTable.swift`; endpoint destruction reuse
        behavior remains covered in the dual-stack worker tests.

        NET-140 converts transport port ownership and wildcard conflict detection.
        `EndpointPortOwnership` replaces the worker's variable-width tuple-keyed
        dictionaries of holder sets and its ReuseAddress set with one fixed owner
        image: exact scalar tuple keys in a half-full open-addressed index, a
        separate width+port aggregate index for the reverse fact wildcard claims
        need, and one doubly linked intrusive claim node per primary or dual-stack
        shadow tuple. Exact conflict lookup inspects only the queried tuple's chain
        plus the same-port wildcard chain; wildcard lookup inspects only holders of
        the queried width+port. Node memory is exactly twice endpoint admission,
        while ReuseAddress membership is exact-key memory bounded by endpoint
        admission. Claim removal unlinks both chains through the node rather than
        scanning unrelated addresses on the port, and backward-shift deletion keeps
        key probes bounded after churn. Raw endpoints remain outside this transport
        ownership because they are copy taps whose equal tuples intentionally do not
        conflict; destruction therefore uses stable endpoint identity rather than
        revocable binding state to decide whether a transport claim exists, releases
        only claims the endpoint actually made, and still takes its scalar binding
        record. Behavioral coverage in
        `tests/TarwinNetTests/EndpointTable.swift` includes socket overlap and
        reuse parity, atomic duplicate/capacity/removal behavior, attachment,
        dictionary-of-sets oracle churn and fixed-capacity deletion probes. Worker
        scale coverage now uses explicit endpoint geometry for its 2,048-binding
        wildcard probe, and
        `tests/TarwinNetTests/RawEndpoint.swift` proves destroying a raw tap cannot
        release a transport endpoint's port ownership.

        NET-143 converts small endpoint option state. One
        `EndpointOptionStateTable` exact-key record per admitted endpoint carries
        pre-handshake TCP options, the numbered KeepAlive parameter template,
        Broadcast, DSCP, HopLimit, ReceiveTimestamps, Linger, BindToInterface,
        stream/datagram/raw buffer choices and ReceiveErrorQueue. The fixed record
        preserves presence for explicit false, zero and default-valued choices;
        BindToInterface is inline `InterfaceName` storage rather than a
        dictionary-retained byte array. Pending TCP options are canonical
        last-set-wins fields rather than an append-and-replay log, repeated mutation
        reuses the same record, clearing the final fact releases it, and endpoint
        destruction removes every option fact atomically. Stream SendBuffer state is
        published only after a live mechanism resize accepts it. Presence,
        round-trip, capacity atomicity, dictionary-oracle churn, move and worker
        destruction/reuse coverage live in
        `tests/TarwinNetTests/EndpointTable.swift`.

        Not converted: the rest of the pump and the worker remain classes holding
        session object boxes and dictionaries or arrays of sessions, mailboxes and
        queued operations, and the other unconverted files of `Sources/TarwinNet`
        remain hosted. NET-141 moved connection-local pump indexes (session
        bindings, pending joins, token attribution, retry membership and adoption
        notifications) into one fixed owner image bounded by connection-table
        capacity, with dictionary-oracle churn coverage and a 100,000-connection
        lookup benchmark. NET-142 moved listener demultiplexing chains into fixed
        intrusive owner memory, made full listener geometry honest through
        `tryAddListener`, and sized worker composition at twice endpoint admission
        for dual-stack primary/shadow listeners. NET-144 then removed the pump's
        per-listener class boxes and registration dictionary: `TcpListenerObjectTable`
        places noncopyable listener objects in aligned fixed owner slots, with a
        free-slot stack, reverse slot-owner facts and an exact-key listener-id index
        in owner words. Registration is atomic across the object table and port
        chains, removal closes half-open state before object destruction, and the
        20,000-listener demultiplexing benchmark now exercises fixed object lookup.
        NET-145 replaces the pump's Background-membership `Set` with one fixed
        exact-key image bounded by connection plus listener object capacity; exact
        scalar traffic ids make creation, mutation, inheritance and destruction
        constant-cost under unrelated population. Pipe memory geometry, pipe
        protocol mechanics, active Fast Open cookie-cache
        geometry, loopback reinjection memory, interface-address inventory, endpoint
        object bindings, reverse endpoint attribution, endpoint creation metadata,
        dual-stack shadow ownership, endpoint-side primary tuple ownership,
        transport port ownership and small endpoint option state no longer belong to
        that remainder. The remaining conversion is therefore session object
        ownership, mailboxes, operation queues and retirement or externalization of
        hosted compatibility adapters.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
