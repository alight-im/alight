# tarwin-net adversarial audit vs Tarwin.md §21 and LibTessera.md §15

Audited at workspace seq 432, suite 186/186. Verdicts are against the spec
text; "gap" means absent or partial in tarwin-net, "boundary" means a
deliberately documented mechanism/composition split. Ordered by severity
within each section.

## §21.1 Stack

### Real divergences from the spec text

1. **ICMP mechanism exists but is not integrated.** The spec lists "ICMPv6
   and ICMP" as kernel-implemented. `Icmp` now provides the mechanism: error
   decode with original-packet tuple extraction both families, echo codec,
   error generation, checksum-validated against independent vectors. Nothing
   consumes it at the wire level: there is still no raw input pipeline feeding
   received errors down. What exists now: `NetPump.inputIcmpError` demuxes a
   decoded error to the owning connection by embedded tuple, applies PMTUD —
   `TcpConnection.reduceMtu` tightens an effective-MSS ceiling that only ever
   decreases (RFC 1191/4443), wiring new — and aborts SYN-SENT connections on
   unreachables per RFC 1122 §4.2.3.9 while treating them as soft errors once
   established. Still absent: wire-level decode feeding that entry point,
   error generation wired to UDP port-unreachable or TCP resets, any ping
   service.
   Neighbor discovery and group membership emit ICMPv6-family messages but do
   not share this layer.
2. ~~Urgent data~~ FIXED this pass, pending spec confirmation of the
   semantic: RFC 9293 urgent-pointer processing with in-stream delivery (the
   only consistent reading — LibTessera §15 exposes no out-of-band surface).
   Urgent-marked bytes are ordinary sequence space end to end; previously
   they were silently dropped at two independent masks, losing stream data.
   Sender-side urgent marking has no §15 surface and does not exist.
3. **TCP keepalive mechanism exists (fixed this pass) but is not wired to
   options.** `TcpConnection.keepalive` implements RFC 1122 §4.2.3.6 probes
   (bare ACK one octet below SND.UNA, idle/interval/count, peer-death
   timeout); it defaults off as the RFC requires. The §15 KeepAlive/Idle/
   Interval/Count options have no composition path to it yet.
4. **BBRv3 is not the default congestion control.** Spec: "BBRv3 by default,
   CUBIC selectable." Reality: cubic is the default and only wired control
   law beside opt-in Prague; `BbrControl` exists as a model but drives
   nothing — it is not wired to pacing enforcement and cannot be selected
   through `TcpControlLaw`. This inverts the spec's default.

### Boundaries that stand (documented, deliberate)

5. Neighbor discovery is resolution-only: no neighbor-unreachability
   detection state machine, no RFC 7217 identifiers, no temporary addresses.
6. IGMPv2/MLDv1 only: no v3/v2 source filtering, no querier election, no
   multicast routing.
7. UDP GSO/GRO (`UdpOffload`) is mechanism-only: neither segmentation nor
   coalescing is integrated into the endpoint send/receive path or the
   interface ring negotiation.
8. MPTCP v1: composed through the session layer. MP_CAPABLE negotiates on
   active and passive opens with silent fallback; the DSS data plane runs
   on the first subflow with table-driven mappings (retransmissions
   rebind), DATA_FIN lifecycle, and windowed 32/64-bit expansion. MP_JOIN
   handshakes validate HMAC both directions on active and passive sides;
   `MpSession`/`MpSessionRegistry` correlate tokens to keys. `MpScheduler`
   binds the send plane to subflows with scheduler-assigned nonlinear
   mappings verified on wire, RFC 6356 LIA coupled windows driving
   window-aware subflow selection, and MP_PRIO backup enforcement.
   MP_TCPRST and the subtype 3–7 control surface (ADD_ADDR HMAC,
   REMOVE_ADDR, MP_PRIO, MP_FAIL, MP_FASTCLOSE) emit and drain. Remaining:
   pump-level session wiring (endpoint writes through the scheduler,
   joined-subflow attachment), MP_FAIL/MP_FASTCLOSE policy semantics, and
   infinite-mapping fallback.
9. RACK-TLP is integrated, but timestamp freshness is not tracked when
   feeding AccECN feedback (conservative: feedback on pure duplicate ACKs is
   ignored). Prague alpha may lag on dupack-heavy loss patterns.
10. No SYN-data / TCP Fast Open. No packetdrill conformance. Loopback target
    (≤ 8 µs round trip) unmeasured — no loopback interface exists in the
    package at all.

## §21.2 Endpoints — zero copy

11. **No zero-copy transmit.** Spec: "Sends of large buffers pin pages and
    transmit without copying." Both `EndpointSend` (stream) and the UDP send
    path copy into bounded kernel staging/egress storage and complete the
    Net operation at copy time. The copying is deliberate backpressure
    design, but there is no large-buffer pin-and-transmit path at any size.
    This is the largest structural gap against §21.2.
12. Receive is closer: `EndpointReceive`/`DatagramReceive` fill pinned
    scatter buffers directly, but "buffers registered in advance, which the
    network stack fills directly" implies a registered-buffer ring the stack
    completes out of order; the implementation fills only in-order
    completions of posted operations. Semantics may satisfy the spec; the
    registration model does not exist as such.

## §21.3 Policy / LibTessera §15 surface

13. Endpoint options with no mechanism behind them (spec §15.2 enum):
    NoDelay (cork exists but is not option-controlled), KeepAlive×4,
    ReceiveBuffer/SendBuffer sizing, Ttl/HopLimit on streams, Broadcast,
    Linger, TcpUserTimeout, TypeOfService, BindToInterface, ReceiveErrorQueue,
    TcpFastOpen, IpV6Only/DualStack (no IPv4-mapped support anywhere),
    ReuseAddress. Multicast options, receive timestamps and UDP cork exist.
14. UDP broadcast send is not implemented (no Broadcast option, no
    limited-broadcast route handling).
15. `EndpointInfo` topic (state, byte counters) not implemented; byte
    counters do not exist in the connection.
16. Entitlement checks are per-operation in the syscall layer that exists
    (accept); the full client/server/local/raw matrix is composition-layer.
    VPN tunnel endpoints and packet-filter probes are out of scope for this
    package by design.

## §21.4 Interfaces and drivers

17. Ring-pair-per-hardware-queue exists; RSS is structural (multiple pairs)
    but no RSS hash/steering logic exists — input demux is single-stream.
18. Hardware offload negotiation (checksum, TSO, receive coalescing, VLAN)
    is not enumerated in the interface capability model; checksum is
    software-always in the wire codecs, TSO/GRO mechanism (`UdpOffload`) is
    disconnected from driver capabilities.

## §21.5 Queueing

19. Fair queuing per flow with virtual-time finish tags, `notBefore`
    pacing, and background-yields-on-congestion all exist and are tested.
    **But congestion control does not set departure times**: cubic/prague
    produce a window, not a pacing rate, and BBRv3 (the control law whose
    model includes rate) is unwired — so pacing enforcement is caller-policy
    with no in-stack source of departure times. QUIC's per-packet transmit
    time maps onto `notBefore` and needs nothing further.
20. QoS is a boolean background flag per packet; "carries the QoS of the
    thread that created it" is composition-layer attribution, correctly out
    of scope here.

## Doc staleness found and fixed in this pass

- README claimed RACK-TLP/SACK retransmission unimplemented (integrated
  since), claimed no ECN/MPTCP (both landed), and described cubic as the
  only control law. Corrected.
