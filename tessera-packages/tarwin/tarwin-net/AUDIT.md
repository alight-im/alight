# tarwin-net adversarial audit vs Tarwin.md §21 and LibTessera.md §15

Originally audited at workspace seq 432, suite 186/186; adversarially
re-swept through workspace seq 923, suite 567/567. Verdicts are against the
spec text; "gap" means absent or partial in tarwin-net, "boundary" means a
deliberately documented mechanism/composition split. Ordered by severity
within each section.

## §21.1 Stack

### Real divergences from the spec text

1. ~~ICMP wire integration and Raw/ICMP endpoint objects absent~~ FIXED.
   `NetPump.input` decodes ICMP/ICMPv6 errors from the wire and feeds
   `inputIcmpError`: embedded-tuple demux applies PMTUD, hardens SYN-SENT
   unreachables into connect failure, and records UDP fatal or extended
   errors. Generation is wired for UDP port-unreachable, TCP reset
   generation answers unclaimed TCP input, and echo requests receive paced
   replies subject to the anti-smurf rules. The composition ping client
   exists. Raw/ICMP endpoints are raw-entitled copy-tap objects with
   bounded mailboxes, packet I/O, checksum ownership and batch operations.
   Their remaining boundaries are explicit: no multicast membership or
   ReceiveErrorQueue mechanism, no More corking, no connected-send meaning,
   and kernel-staged rather than registered-ring receive copies.
2. ~~Urgent data~~ FIXED this pass, pending spec confirmation of the
   semantic: RFC 9293 urgent-pointer processing with in-stream delivery (the
   only consistent reading — LibTessera §15 exposes no out-of-band surface).
   Urgent-marked bytes are ordinary sequence space end to end; previously
   they were silently dropped at two independent masks, losing stream data.
   Sender-side urgent marking has no §15 surface and does not exist.
3. ~~TCP keepalive not wired to options~~ FIXED. The §15 KeepAlive,
   KeepAliveIdle, KeepAliveInterval and KeepAliveCount options compose into
   `TcpConnection.keepalive` with socket units and persistent parameter
   state; readback is symmetric and boundary-tested. Rejected sequence,
   timestamp and ACK values do not reset the peer-activity clock.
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

### Boundaries that stand (documented, deliberate)

5. Neighbor discovery is resolution-only: no neighbor-unreachability
   detection state machine, no RFC 7217 identifiers, no temporary addresses.
6. IGMPv2/MLDv1 only: no v3/v2 source filtering, no querier election, no
   multicast routing.
7. UDP GSO/GRO is composed through the interface ring contract: oversized
   datagrams merge only when the interface advertises re-segmentation, and
   driver-reported coalesced trains split through ordinary receive demux.
   Driver coverage remains partial: virtio-net consumes receive checksum
   reports and simple transmit checksum requests, while no driver yet consumes
   segmentation requests or negotiates receive coalescing.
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
   subflows wait for a valid DSS on the initial path; the peer's MP_CAPABLE
   C flag prohibits joins to its initial source address and port. An
   unconfirmed initial mapping stays on that path even under publication
   backpressure.
   TCP Fast Open adoption preserves the accepted prefix outside DSS space
   and maps an unaccepted SYN suffix as the first session flight. An
   empty-stream close retries MP_CAPABLE and probes for a Data ACK before
   sending DATA_FIN, including after a lost third ACK; retransmitted
   SYN/ACKs also receive the unconfirmed MP_CAPABLE. Early server TFO
   output enters TCP before the final ACK with ordinary cumulative-ACK
   retransmission semantics. An unacknowledged active suffix continues
   immediately in contiguous post-handshake segments; in multipath use
   those fragments share one immutable MP_CAPABLE first-data mapping.
   MP_JOIN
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
   fall back to plain TCP for peers without it. Passive MP_JOIN resolves
   live session tokens, refuses collisions, and attaches without creating
   a second accepted endpoint; a session lost during the handshake gets a
   retryable reset. Worker-managed MP_CAPABLE keys check live sessions,
   connections and half-open negotiations for token collisions, redraw a
   bounded number of replacements, and fall back to ordinary TCP when no
   unique key is available. Worker-managed MP_JOIN handshakes use session-scoped,
   single-use PRF nonces on both sides and stable source-address IDs;
   the initial address has ID zero, ADD_ADDR uses the same local bindings,
   and exhaustion rejects new addresses. IDs remain reserved after
   REMOVE_ADDR. Initial and joined subflows retain both wire address IDs
   and observed peer addresses, including distinct NAT-visible addresses;
   ADD_ADDR reserved flags are ignored on receipt; valid advertisements
   are retained by peer ID and receive retryable echoes. Peer REMOVE_ADDR
   ignores unknown IDs, withdraws known peer addresses without closing
   live paths, and blocks new joins unless a live ID confirms the exact
   target. Retryable TCP probes validate activity on affected paths.
   Three unanswered probes lead to a retryable ordinary TCP RST and local
   subflow cleanup; valid peer activity before that publication cancels
   closure. Sender-side withdrawal removes affected local subflows from
   new scheduling, drains already assigned data, and closes live paths
   with retryable ordinary FIN.
   Lower-level listeners with custom join policy must supply their
   own nonce and address-ID discipline. A backpressured
   mapping arms a retry deadline; if its unpublished slice no longer fits
   the window or MSS, the scheduler shortens it and returns the tail and
   DATA_FIN for later assignment. DSS option space is reserved inside the
   path MTU. When a zero
   window blocks unscheduled session data, one mapped byte enters TCP's
   persist machinery and is retransmitted until the window opens. Probes and
   MTU-driven retransmission fragments of an already-published mapping retain
   the original immutable coverage and whole-mapping checksum; following
   in-span fragments carry no fresh mapping.
   Joined subflows inherit the MP_CAPABLE checksum decision in both
   directions. Multi-subflow checksum
   failure now closes the affected subflow with a TCP RST carrying MP_FAIL
   at the exact failing DSN. A checksum failure stops further payload on
   that subflow and discards buffered connection-level data from the failed
   DSN onward. Missing or unexpected mapping checksums cause a retryable
   MPTCP-specific TCP reset and reinjection on surviving subflows.
   Session-mode checksum validation reassembles finite mappings spanning
   TCP segments before validating or exposing their bytes, including
   fragments retained out-of-order by the TCP receive window. MP_CAPABLE
   first-data mappings use the same spanning rule; ACK-only DSS does not
   compete with a pending span, while identical immutable mapping repeats
   remain tolerated retransmissions.
   A valid inbound MP_FASTCLOSE terminates the endpoint and schedules
   retryable TCP resets on the remaining subflows; outbound fast close uses
   option R with a retryable MP_FASTCLOSE RST on each active subflow.
   Pending session control output arms a retry deadline when egress is full.
   A sole subflow now requests checksum fallback with an MP_FAIL ACK carrying
   the exact failing DSN. Published MP_FAIL ACKs retransmit with TCP-RTO
   backoff until a reverse MP_FAIL or subflow teardown ends the exchange.
   Unsolicited inbound MP_FAIL receives the required reverse-direction
   MP_FAIL. Both checksum and option-stripping fallback arm a zero-length
   infinite mapping, repeat that immutable mapping on data or FIN until one
   carrier is TCP-acknowledged, then end MPTCP signaling permanently. The
   inbound infinite mapping restores linear sequence truth after checksum
   failure, maps subsequent plain-TCP payload and FIN into the session,
   stops Data ACK generation, and switches send-buffer settling to subflow
   acknowledgments alone. If fallback begins with multiple subflows, the
   carrying subflow survives and the others leave scheduling, return
   unacknowledged connection data, and close with retryable plain TCP RSTs.
   New joins are refused once fallback begins.
   An unconfirmed joined subflow, or initial subflow
   after any join, whose data is acknowledged without DSS is removed from
   scheduling and closed with a retryable middlebox-interference MP_TCPRST.
9. RACK-TLP is integrated. AccECN feedback now tracks freshness through
   strictly advancing echoed send timestamps: fresh duplicate ACKs feed
   Prague with zero newly acknowledged bytes, while same/older echoes remain
   superseded and are ignored. The RFC 9768 byte-counter TCP option now has
   wire parsing for both orders and legal truncated prefixes, receiver byte
   counting, full three-field emission, handshake path probes, modulo-2^24
   sender decode, and exact ECEB input to Prague. Active clients repeat the
   handshake probe on the first data segment with MTU space reserved, omit
   the option when that probe retransmits, ignore the incoming option stream
   after incorrectly zeroed initial EE0B/EE1B fields, and disable ECN-capable
   sending when CE bytes advance without the reconciled CE packet counter.
   Remaining partial behavior is operational rather than wire-format absence:
   emission never truncates fields to fit tight option space, repetition
   scheduling is simple every-changed-ACK feedback, and generalized
   option-loss detection/disablement beyond the first-data probe is absent.
10. ~~No SYN-data / TCP Fast Open~~ FIXED. RFC 7413 wire handling,
    passive and active promotion/fallback behavior, composition-owned key
    rotation, exact remote cookie caching, endpoint option 20 and
    pre-handshake mutation rules are implemented and tested. Packetdrill
    conformance is partial rather than absent: a deterministic
    packetdrill-notation parser and connection harness now verifies active
    and passive handshake, ordered data, syscall return values, established
    no-ACK input rejection, out-of-order acknowledgments, graceful close,
    fast retransmit and timeout retransmission after ACK loss. TCP option
    annotations now cover MSS, SACK-permitted, window-scale, nop/eol and
    packetdrill's `<...>` wildcard, with inbound wire generation and outbound
    semantic assertions; an upstream-shaped passive close case runs in that
    notation. The unmodified upstream corpus, timestamps, blocking-syscall
    completion modeling, further option kinds and timing-tolerance semantics
    remain absent. Loopback is now composed through the
    worker's interface kind: a loopback generation publishes transmit
    frames into reinjection rather than a bridge or driver queue, and the
    same-pass drain completes the loopback handshake without a cross-pass
    hop. An endpoint-visible request-response microbenchmark measures the
    host path, but host debug timing is not the §21.6 reference-device
    release gate; the ≤ 8 µs target remains unverified until the native
    performance gate runs on reference hardware.

## §21.2 Endpoints — zero copy

11. **Zero-copy transmit is partial.** Spec: "Sends of large buffers pin
    pages and transmit without copying." UDP now has an endpoint-driven
    contiguous pin-and-transmit path: one nonempty contiguous Buffer can be
    checksummed in place, grouped with the kernel-owned IP/UDP header as the
    first EX-108 scatter vector, published through `NetTxBridge` without a
    payload copy, and completed only after bridge completion releases the
    pin. Cancellation likewise cannot complete before the pin is released.
    The path is deliberately narrow: empty payloads, multi-vector gather,
    corked sends, `sendMany`, oversize datagrams and all TCP emission remain
    copy-mode. TCP still needs a separate ownership decision because
    retransmission requires stable payload until acknowledgment. Thus §21.2
    is implemented for contiguous UDP datagrams, not yet as the general
    large-buffer endpoint contract.
12. Receive is partially registered and direct. UDP `Endpoint.receive` and
    `Endpoint.receiveFrom` now register one-shot scatter destinations when
    no datagram is already queued; validated input writes payload bytes
    straight into the pinned destination, completions are independent and
    can leave submission order when a later buffer fits a datagram the head
    would truncate. ReceiveBuffer remains the admission budget, cancellation
    withdraws an unfilled registration, and a user-memory fault consumes its
    datagram with an error rather than duplicating partially written bytes.
    Already queued datagrams, `receiveMany`, batch peek and all stream
    receives still use the kernel-staged completion-copy path, so §21.2's
    general registered-buffer model remains incomplete.

## §21.3 Policy / LibTessera §15 surface

13. Endpoint option coverage is now mostly wired. Implemented and
    boundary-tested: NoDelay, KeepAlive×4, datagram ReceiveBuffer/SendBuffer
    budgets, Ttl/HopLimit including live stream mutation, Broadcast, Linger,
    TcpUserTimeout, TypeOfService/DSCP including live stream mutation,
    BindToInterface, ReceiveErrorQueue, TcpFastOpen, ReuseAddress, multicast
    options and receive timestamps. Raw/ICMP endpoints implement
    ReceiveBuffer, Broadcast, HopLimit/Ttl, TypeOfService and timestamps.
    Deliberate `Unsupported` results rather than silent no-ops remain where
    the backend lacks the mechanism: stream buffer resizing (fixed handshake
    window scaling), IpV6Only/DualStack (no IPv4-mapped backend), raw
    SendBuffer/More, and raw multicast membership, multicast loop/ttl and
    ReceiveErrorQueue knobs.
14. ~~UDP broadcast send absent~~ FIXED. Broadcast is a datagram/raw u32
    gate; limited-broadcast egress rejects unless enabled, while multicast
    is never miscounted as broadcast.
15. `EndpointInfo` exists in the 96-byte topic shape with state, local and
    peer tuples. Stream, datagram, raw/ICMP and multipath byte counters count
    accepted application payload and delivered application payload at their
    endpoint surface. Multipath state and tuple remain leading-subflow facts;
    the byte counters are session totals.
16. Entitlement checks are per-operation in the syscall layer that exists
    (accept); the full client/server/local/raw matrix is composition-layer.
    VPN tunnel endpoints and packet-filter probes are out of scope for this
    package by design.

## §21.4 Interfaces and drivers

17. Ring-pair-per-hardware-queue exists and `RssKey` implements the
    Toeplitz hash used for queue selection. `NetInterface` can now carry
    the driver-programmed RSS key and expose `RssIngress`; `NetWorker`
    accepts queue-tagged frames, reclassifies proven TCP/UDP tuples into
    logical hash lanes, preserves per-lane FIFO and drains lanes
    round-robin rather than as one global FIFO. `NetRxBridge` now owns one
    bounded physical RX queue per hardware queue, routes completions only
    to the named queue, synchronizes before delivery and recovers all
    queues through one atomic domain-drain decision. Non-power-of-two
    queue counts steer through the registered hash-slot indirection table.
    Driver-runtime composition now exists: NetRxDriver owns the DMA frame
    pool, keeps each hardware queue filled, resolves completed pins into
    wire bytes for the worker pass with the offload report verbatim, and
    reposts every consumed buffer automatically — sync failure retains
    the completion for retry without re-receiving.
18. `InterfaceOffloads` now enumerates checksum, TCP segmentation, UDP
    segmentation, receive coalescing and VLAN capabilities, loopback is
    a first-class driverless interface kind, and network ring entries carry
    validated offload flags plus segment size in the previously unused
    record words (zero-filled legacy records decode unchanged). Remaining
    gap: the transmit queue propagates validated offload requests from each
    TxPacket into the ring descriptor (invalid shapes are rejected at
    enqueue, never wedging a flow), and receive delivery carries the
    driver's offload report — flags and segment size — verbatim to the
    consumer. Receive GRO is now consumed end to end: the worker pass
    splits a driver-reported coalesced train into independent datagrams
    through the ordinary mailbox demux, preserving RSS flow affinity, and
    receive checksum offload is consumed for UDP and TCP alike: each wire
    decoder skips only the checksum comparison when the driver reported
    validation, never any structural check. Transmit checksum offload is consumed for UDP:
    checksum-capable interfaces receive partial-encoded frames and the TX
    publication marks the offload request exactly per frame. Transmit
    segmentation is decided per datagram: oversized datagrams merge for
    hardware re-segmentation when the interface reports the offload and
    expand in software into per-segment wire packets otherwise. TCP
    transmit checksum offload is consumed the same way: paths are stamped
    at construction, resets encode partial through the same contract, and
    the TX publication marks the bit exactly per frame. The virtio-net
    driver now negotiates GUEST_CSUM and translates NEEDS_CSUM/DATA_VALID
    receive reports into ring checksum-validation metadata. It also
    negotiates CSUM and translates simple TCP/UDP transmit checksum requests
    into exact virtio csum_start/csum_offset header fields. Remaining driver
    gap: no segmentation request is consumed, no receive coalescing feature
    is negotiated, and checksum offload does not yet cover VLAN or IPv6
    extension-header shapes.

## §21.5 Queueing

19. Fair queuing per flow with virtual-time finish tags, `notBefore`
    pacing, and background-yields-on-congestion all exist and are tested.
    Congestion control now supplies departure rates: BBRv3 uses its model
    pacing rate, cubic/Prague derive window-over-SRTT rates, NetPump
    synchronizes those rates into per-connection pacers, and all connection
    emission routes through paced egress. QUIC's per-packet transmit time
    maps onto `notBefore` and needs nothing further.
20. QoS is a boolean background flag per packet; "carries the QoS of the
    thread that created it" is composition-layer attribution, correctly out
    of scope here.

## Doc staleness found and fixed in this pass

- README claimed RACK-TLP/SACK retransmission unimplemented (integrated
  since), claimed no ECN/MPTCP (both landed), and described cubic as the
  only control law. Corrected.
