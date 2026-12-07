import DocKit

/// Conceptual architecture of the Tarwin network stack: mechanism objects,
/// serialized composition, interface ownership and the kernel-profile memory
/// boundary.
@DocPage(title: "Tarwin network architecture", path: "tarwin/net/architecture")
enum TarwinNetArchitectureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's network stack is built as a set of small synchronous mechanisms composed by one serialized network worker. The mechanisms own wire truth: packet parsing, checksums, reassembly, TCP sequence state, congestion control, multipath session state, neighbor discovery, filtering and queueing. The composition owns object identity, endpoint authority, memory supply, interface epochs, scheduling and completion reporting. This separation is deliberate: wire behavior can be tested deterministically without a kernel, while the kernel composition can replace allocation-heavy hosted ownership with fixed memory without changing protocol semantics.
        """#)

        DocText("Mechanism before objects").docHeading(1).tocID("mechanism-before-objects")

        DocText(#"""
        A mechanism never creates an endpoint, looks up a process, performs a name lookup or decides policy. It answers narrow questions: whether a segment belongs to a connection, which acknowledgment must be emitted, whether a datagram can be admitted, when a retransmission is due, or which neighbor should resolve a next hop. Every input is serialized by its owner. Output is handed synchronously to the caller as bytes or byte views, so the mechanism neither transmits nor depends on a driver's lifetime.
        """#)

        DocText(#"""
        `TcpConnection` is the model for this boundary. It owns sequence state, reassembly, flow control, loss recovery, timestamps, selective acknowledgments, accurate-ECN state and congestion-control inputs. It does not own a socket object, a route, a port ring or a host interface. `TcpListener` owns half-open handshakes and promotion decisions, while the composition supplies promotion memory through a factory. UDP likewise separates binding and demux state from endpoint completion machinery.
        """#)

        DocText("Composition is serialized").docHeading(1).tocID("serialized-composition")

        DocText(#"""
        `NetPump` is the protocol scheduler. It holds connection and listener state, demultiplexes reversed tuples, drives timers, applies pacing and moves bytes between endpoint operations and transport state. `NetWorker` is the object composition above it: endpoint creation and destruction, option state, application policy, tunnels, filters, accept queues, signal invalidation and completion behavior. One generation of one interface is serviced in one serialized pass. Objects do not take independent locks around transport state; epoch and object checks happen before mutation.
        """#)

        DocText(#"""
        The worker's readiness model is event-invalidated. Mutations record which connection, listener, session, mailbox or raw endpoint became dirty, and only the affected endpoint signal is recomputed. A quiet pass does not scan unrelated endpoints. This is an operational requirement, not an optimization layered on top: thousands of endpoints must not make an unrelated packet cost thousands of endpoint inspections.
        """#)

        DocText("Interfaces and epochs").docHeading(1).tocID("interfaces-and-epochs")

        DocText(#"""
        `InterfaceRegistration` is the driver-facing fact of an interface: identity, hardware queues, MTU, checksum, segmentation, receive-coalescing and VLAN capabilities. `NetInterface` is the hosted owner form. Loopback is a first-class driverless kind, but it is not an unqueued bypass: frames enter the same departure-time and fair-queue machinery and reinject only when due. Reinjection itself uses the fixed-memory `LoopbackQueue` (NET-133), so a full loopback path is ordinary transmit backpressure rather than unbounded worker growth. That keeps ordering, pacing, memory geometry and backpressure visible even when no hardware exists.
        """#)

        DocText(#"""
        Every queue generation is epoch-disciplined. A driver restart increments the epoch, stale completions are refused, packet pins survive only through the documented DMA-domain handoff, and dependent neighbor or listener state is invalidated with the interface generation. Multi-queue receive uses the programmed RSS key and indirection table. If hardware steering cannot be reproduced exactly, composition refuses the registration rather than collapsing traffic into a differently ordered lane.
        """#)

        DocText("Queueing and pacing").docHeading(1).tocID("queueing-and-pacing")

        DocText(#"""
        Transmission is a fair queue of flows with virtual-time finish tags and per-packet earliest departure times. Congestion control supplies a rate: BBR uses its model pacing rate, while CUBIC and Prague derive a window-over-SRTT rate. The pump turns that rate into departure times and the interface queue enforces them. A datagram sender can also supply an explicit transmit time; the flow pacer treats it as the earliest departure of that packet rather than bypassing the queue.
        """#)

        DocText(#"""
        Backpressure is memory geometry, not silent loss. A full connection table refuses promotion or insertion before protocol state commits. A full TCP output or flight ring refuses new sequence commitment until acknowledgments free memory. A full datagram egress ring refuses the send. A full multipath control or echo queue leaves peer evidence in the subflow rings for a later service pass. These refusals are observable and retryable; they are how the stack remains bounded under load.
        """#)

        DocText("Fixed memory and the kernel profile").docHeading(1).tocID("kernel-profile-memory")

        DocText(#"""
        The kernel profile is the central unfinished migration. Network mechanisms are being converted file by file so the whole module can compile as allocation-free Embedded Swift. A converted mechanism formats its tables, rings and indexes in owner-supplied words or bytes. Hosted forms allocate that memory once and adapt array- or class-based surfaces; they are not independent protocol implementations. The check in `tarwin-net/check-kernel-profile.sh` compiles the converted set for aarch64, x64 and rv64 with allocations disabled and rejects collection, class and string machinery in converted files.
        """#)

        DocText(#"""
        `TcpConnection` is the keystone already converted: receive reassembly, output bytes, flights, reference holds, multipath mappings, subflow events and emission scratch all live in slabs fixed at creation. `ConnectionTable` places connection objects and those slabs in owner memory. `TcpListener` formats half-open and join-reset tables in owner memory and uses a composition factory for promotion. `TxBridge`, `RxDriver`, UDP and raw mailboxes, Ethernet links and the multipath data planes follow the same rule. The multipath pipe has one owner-supplied layout (`MpPipeLayout`, NET-130): ordered output, send and receive rings, scheduler indexes, integrity/fact/pending tables, control queues and session records are slices of one memory image rather than independent hosted allocations. NET-131 puts `MpPipe` and its pipe-facing fixed scheduler in the kernel-profile compiled set. Their Embedded shape carries no allocation owner and no allocating constructor; kernel composition supplies the measured image directly, while the hosted pump retains that image explicitly in its session owner box. Above the transport mechanisms, the worker has begun the same owner-graph conversion: Fast Open cookies, loopback reinjection frames, interface-address inventory, endpoint-object bindings, reverse endpoint attribution, creation metadata, dual-stack shadow ownership and endpoint-side primary tuple ownership are fixed memory rather than dictionaries or growing arrays (NET-132 through NET-139). Endpoint creation now has explicit endpoint-memory geometry: a full binding table refuses the new object before attribution, metadata or protocol state commits, while rebinding an existing endpoint never consumes more memory. Reverse attribution is exact-key fixed storage as well: pump connection, session and listener invalidations resolve to their owning endpoint without scanning unrelated endpoints, and the listener table's doubled capacity is the explicit geometry of a dual-stack endpoint's primary and shadow listeners. Creation metadata likewise occupies one fixed record per admitted endpoint, so family, protocol, dual-stack identity, creation-time Background QoS and the pre-bind IPv6-only override cannot grow hidden memory after admission. Dual-stack shadow ownership follows the same rule: primary/shadow listener associations are exact fixed indexes, and an IPv4 shadow port claim is one scalar wire-order address plus port record per endpoint rather than a dictionary-owned byte array. Primary tuple ownership is scalar too: the endpoint's four- or sixteen-byte local address is packed with width and port in fixed exact-key storage, while byte arrays exist only transiently at readback and packet-composition boundaries. NET-140 extends that fixed ownership below the tuple record: exact scalar port-owner keys, width+port wildcard-reverse keys, doubly linked holder nodes and ReuseAddress membership share one measured image, so bind conflict detection and destruction no longer depend on dictionaries of holder sets. NET-141 moves the pump's connection-local facts — session bindings, pending joins, token attribution, exact retry membership and adoption notifications — into one owner-measured image bounded by connection capacity. NET-142 moves listener demultiplexing into fixed intrusive chains keyed by destination port; input cost follows only that port's chain, and worker composition explicitly reserves twice endpoint admission for dual-stack primary and shadow listeners. NET-143 then gathers small endpoint options into one exact-key record per admitted endpoint: pre-handshake TCP choices, KeepAlive parameters, broadcast, DSCP, hop limit, timestamps, linger, interface constraint, buffer choices and receive-error state. Presence survives distinctly for explicit false, zero and default-valued choices, the interface constraint is inline fixed-name storage rather than a retained byte array, repeated mutation reuses the record, and destruction removes every fact in one exact-key removal. NET-144 places pump listener objects themselves in fixed owner memory: every noncopyable `TcpListener` occupies one aligned object slot, while a free-slot stack, reverse slot-owner facts and an exact-key listener-id index replace the former dictionary of class boxes. Listener backlog storage remains the mechanism-level owner boundary already provided by `TcpListener`; the conversion removes object-box ownership, not the composition's responsibility to size backlog tables. NET-145 puts the pump's Background-traffic membership in one fixed exact-key image bounded by connection plus listener object capacity; connection and listener ids are already disjoint scalar namespaces, so creation, explicit mutation, inheritance and destruction need no Swift `Set`. The remaining heavy objects are session object ownership, mailboxes, operation queues and the hosted adapters; until they are retired or moved outside the kernel module, TarwinNet cannot enter the kernel image.
        """#)

        DocText(#"""
        The pipe's endpoint surface follows the same ownership rule. Kernel composition writes contiguous caller memory through `write(_: PacketBytes)` or moves a wrapped TCP payload as two adjacent fixed pieces, receives or peeks ordered bytes directly into caller memory, and drains control evidence as fixed `MpControlEvent` values. Array-valued read, peek, control-drain and collection-write conveniences are hosted renderings over those primitives. They are useful compatibility surfaces, but they are not additional protocol state and must not become the kernel composition's data path.
        """#)

        DocText("Zero copy").docHeading(1).tocID("zero-copy")

        DocText(#"""
        Large stream sends can carry pinned source ranges. A transmission or retransmission forms a scatter packet from a kernel-owned header and the referenced payload vectors, publishes it only on an interface whose generation supports the required offload behavior, and completes the source when acknowledgment proves the bytes delivered or when the connection abandons them. Loopback, tunnels, packet filters, multipath and Fast Open copy because those paths need contiguous bytes or independent ownership. Cancellation copies what the stream still needs once; unreadable memory resets the connection rather than transmitting corrupt data.
        """#)

        DocText(#"""
        Datagram zero copy uses the same scatter publication model for vectored payloads. The checksum is the checksum of the logical concatenation, including odd-length vector boundaries; it is not a vector-by-vector checksum. A segmented or coalesced packet is valid only when the interface generation negotiated the corresponding offload. Otherwise software produces independent wire-valid datagrams or refuses admission according to the endpoint's geometry.
        """#)

        DocText("Policy and authority").docHeading(1).tocID("policy-and-authority")

        DocText(#"""
        Transport mechanism never substitutes for authority. Endpoint creation and operation calls receive entitlements and caller identity from composition. The network service's per-application interface decision is explicit `NetworkAuthority`; denying an application revokes its existing transport state without emitting a FIN, RST or multicast leave. Packet filters are ordered ingress and egress hooks, with redirect validation fail-closed to live tunnel endpoints. VPN tunnels are endpoints with longest-prefix selection and bounded handoff rings. These are kernel packet mechanisms; syscall registration and production network-service routing remain composition responsibilities.
        """#)
    }
}
