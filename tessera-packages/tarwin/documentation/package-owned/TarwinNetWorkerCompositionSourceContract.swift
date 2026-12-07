import DocKit

/// Package-owned worker-composition contract converted from `tessera-packages/tarwin/tarwin-net/WORKER.md`.
///
/// The conversion preserves the source prose, tables, links, decision records and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-net worker composition — design", path: "tarwin/net/worker-composition-source-contract")
enum TarwinNetWorkerCompositionSourceContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Continuation of COMPOSITION.md. Lane ownership: same composition lane.
        Spec sources: Tarwin.md §21 (endpoints, policy, queueing), §10 (syscall
        conventions), LibTessera §15 (endpoint semantics). Harness precedent:
        drivers/virtio/Tools/BlockQTest AcceptInterop — endpoint objects are kernel
        objects, streams resolve through object identity, operations submit through
        port rings and complete asynchronously.
        """#)

        DocText("1. What the worker is").docHeading(1).tocID("1-what-the-worker-is")

        DocMarkdown(#"""
        One serialized network task per interface generation inside `tarwind`
        (HS-001: the network stack runs in the kernel process, not a daemon). The
        worker owns:

        - `NetPump` — indexed connection table, timers, session/pipe state,
          registration-linked listener input
        - `NetTxBridge` per interface — egress publication onto driver rings
        - `NetInterface` registry — epochs, offloads, link state
        - endpoint object table — kernel object identity → live binding
        - the syscall provider implementing endpoint* calls

        Nothing in the worker takes a lock: the task's serialization IS the
        synchronization, matching the mechanism layer's caller-serializes
        convention. Syscall handlers never block; they submit state into the
        worker's queues and the task loop completes operations asynchronously
        through port rings.
        """#)

        DocText("2. Object model").docHeading(1).tocID("2-object-model")

        DocText("2.1 Endpoint objects").docHeading(2).tocID("2-1-endpoint-objects")

        DocMarkdown(#"""
        `TarwinKind.endpoint` objects come in three binding states:

        1. **unbound** — fresh from `endpointCreate`; options settable, nothing else
        2. **bound listener** — after `endpointListen`; owns a `TcpService`-level
           listener registration inside the pump (tuple + interface + epoch)
        3. **stream** — either an outbound connection (`endpointConnect`) or an
           accepted inbound stream (`endpointAccept` completion). Owns a pump
           connection id or an MPTCP session id.

        Datagram endpoints (UDP) bind a `UdpMailbox`; `endpointSendTo/ReceiveFrom`
        and the Many variants operate on those. The object header's koid is the
        identity key throughout — handle resolution gives the object pointer, the
        worker table maps object koid → binding.
        """#)

        DocText("2.2 Stream identity for accept").docHeading(2).tocID("2-2-stream-identity-for-accept")

        DocMarkdown(#"""
        `endpointAccept` completes by handing the caller a NEW endpoint object
        (AcceptInterop precedent: the completion carries a handle to a freshly
        minted child endpoint object). The worker creates the object at promotion
        time — when the listener's half-open completes — and the accept operation's
        `resolve` closure maps object identity to the live `TcpAcceptedStream`.
        Object creation is worker business because only the worker knows when
        promotion happens.
        """#)

        DocText("3. Syscall surface").docHeading(1).tocID("3-syscall-surface")

        DocMarkdown(#"""
        Provider shape follows tarwin-device precedent: `TarwinNetCalls` implementing
        `CallProvider`, registered in the kernel dispatch table.

        | call | shape | authority |
        | --- | --- | --- |
        | endpointCreate | sync: mint object, install handle in caller | `tessera.network.client` or `.server` or `.local` per flags |
        | endpointBind | sync: fix local tuple on unbound endpoint | object rights |
        | endpointListen | sync: register listener in pump | `tessera.network.server` |
        | endpointConnect | async: complete when handshake finishes/fails | `tessera.network.client` |
        | endpointAccept | async: complete at next promotion | server + listener |
        | endpointSend/SendMany/SendTo | async stream ops (EndpointSend exists) | stream rights |
        | endpointReceive*/Many/From | async stream ops (EndpointReceive exists) | stream rights |
        | endpointShutdown | sync direction teardown (EndpointShutdown exists) | stream rights |
        | endpointSetOption/GetOption | sync: option → mechanism map | object rights |

        Async operations pin caller buffers, submit through the caller's port ring
        and complete exactly once — withdraw semantics already implemented in the
        Endpoint* operation types. The worker's task loop is what polls them:
        `poll(at:ports:…)` runs inside the loop, never in the syscall handler.
        """#)

        DocText("3.1 Entitlement checks (§21.3)").docHeading(2).tocID("3-1-entitlement-checks-21-3")

        DocMarkdown(#"""
        Entitlements live in the job tree (`JobLimits.entitlements` bitmap in the
        test harness). The provider reads the caller's entitlement bits at
        create/bind/listen/connect time and nowhere else — authority is object
        rights after creation. `tessera.network.local` covers link-local and
        multicast-only endpoints: a `.local`-created endpoint that later connects
        or binds a non-local address is denied at that point (recheck at bind/
        connect because locality is a property of the tuple, not the object).
        Exact bit assignments come from the entitlement catalogue — if the
        catalogue has no network bits yet, this lane adds them.
        """#)

        DocText("3.2 Option map (COMPOSITION.md §2, mechanism side landed)").docHeading(2).tocID("3-2-option-map-composition-md-2-mechanism-side-landed")

        DocMarkdown(#"""
        endpointSetOption keys → mechanism calls: NoDelay → corkSmallWrites,
        KeepAlive×4 → keepalive, TcpUserTimeout → userTimeout, Ttl/HopLimit →
        egress hops, ReceiveTimestamps, BindToInterface → route constraint,
        Broadcast → UDP flag, DualStack/IpV6Only/ReuseAddress → binding policy.
        GetOption reflects current values. Unknown keys → Unsupported.
        """#)

        DocText("4. Task loop").docHeading(1).tocID("4-task-loop")

        DocMarkdown(#"""
        One pass of the serialized loop:

        1. **ingress**: drain driver RX rings (or tunnel injection staging) →
           `inputWire`/`inputDatagram` → reassembly → demux; ICMP errors feed PMTUD.
           Automatic MPTCP adoption reports drain by connection id through the
           worker's reverse endpoint index — never by scanning the endpoint table.
        2. **timers**: expire timer wheel — retransmission, persist, TLP,
           keepalive, cork deadlines, session service
        3. **operations**: poll every outstanding async operation (accept/connect/
           send/receive) against current stream state; completions post to caller
           port rings
        4. **egress**: pump connections/sessions/UDP through paced publish into
           `NetTxBridge`; bridge drains onto driver rings honoring departure times
        5. **loopback**: drain the loopback interface's `NetTxBridge` when each
           packet's departure time arrives, then `drainLoopback` until empty —
           looped frames re-enter ingress within the same pass when due (≤ 8 µs
           loopback target forbids a cross-pass hop), while §21.5 pacing and fair
           queuing still apply. The bridge's next departure is part of the task's
           next wake deadline, so a future-paced packet cannot sleep behind an
           otherwise idle worker.

        The loop runs on wake sources: RX ring notification, timer expiry, new
        syscall submission, loopback publication. Between wakes the task sleeps —
        no polling.
        """#)

        DocText("5. MPTCP in the worker").docHeading(1).tocID("5-mptcp-in-the-worker")

        DocMarkdown(#"""
        Sessions already live in the pump with automatic adoption. The worker's
        only additions: `endpointConnect` with multipath flags keys the connection
        with a caller-supplied or generated key; accepted capable streams adopt
        sessions without endpoint involvement (already true); joined subflows never
        surface as endpoints — they are internal subflow connections of the
        session's endpoint. EndpointInfo (through `handleInfo` or the option
        surface) reports session state: subflow count, per-subflow tuples,
        data-level bytes.
        """#)

        DocText("6. EndpointInfo state mapping").docHeading(1).tocID("6-endpointinfo-state-mapping")

        DocMarkdown(#"""
        State enum: unbound / bound / listening / connecting / established /
        closing / closed + bytesSent/bytesReceived (already on TcpConnection) +
        session subflow summary when multipath. Surfaced through the info call
        the object system routes here.
        """#)

        DocText("7. Implementation order").docHeading(1).tocID("7-implementation-order")

        DocMarkdown(#"""
        1. **Design validation harness**: worker harness mirroring AcceptInterop
           but driving through a worker object — proves the loop shape before
           kernel wiring. `NetWorker` type in tarwin-net: pump + bridge +
           endpoint table + operation queues + one `runPass` implementing §4.
        2. **endpointCreate/Bind/Listen/Connect synchronous surface** in the
           worker table, with entitlement checks.
        3. **Accept operation integration**: worker mints child objects at
           promotion, EndpointAccept polls in the loop.
        4. **Send/Receive/Shutdown integration**: stream resolution through the
           endpoint table, operations polled in the loop.
        5. **Options + EndpointInfo.**
        6. **Datagram endpoints** (SendTo/ReceiveFrom/Many).
        7. Kernel registration: TarwinNetCalls provider + dispatch table entry —
           the seam where tarwind picks it up. This step is integration with the
           kernel composition, owned here only up to the provider interface.

        Each step is one changeset with harness proof. Steps 1–6 are pure
        tarwin-net; step 7 touches tarwin-syscall registration.
        """#)

        DocText("8. Status at sequence 649").docHeading(1).tocID("8-status-at-sequence-649")

        DocMarkdown(#"""
        Steps 1–7 landed. The provider seam is real: EndpointSyncCalls decodes the
        §15.3 wire contract for create/bind/listen/setOption/getOption
        (synchronous) and connect/accept/send/receive (asynchronous, completion
        through the caller's port), plus shutdown (synchronous, write emits FIN,
        read is local end-of-stream). Copy-mode v1: send copies buffer contents at
        submission, receive scatters into the vector at completion — both stricter
        than §2.4 requires, never observable. Peek is honestly Unsupported.
        EndpointInfo produces the §15.2 96-byte topic from binding + TCP state.
        A real protocol bug fell out of the accept debugging: owed ACKs (the
        handshake-completing one above all) stranded when no unrelated timer
        pressure existed — inputWire now pumps connections in-pass after input.

        Update at sequence 683 — the copy-mode ceiling is reached, deliberately:

        - sendMany/receiveMany landed (56-byte Datagram records, flat-memory
          harness upgraded because copyIn/copyOut need contiguous addressing).
        - pin/zero-copy analysis closed: §2.4 makes caller-memory stability the
          CALLER's contract, so pinning machinery is unnecessary — what matters
          is WHEN bytes cross the boundary. Stream send defers the copy to write
          time (span references retained, copied just-in-time as the stream
          accepts them, mid-operation copy faults surface as error completions);
          receive already scatters directly into user memory at completion;
          datagrams emit-or-drop at submission so deferred copy is meaningless.
          Zero-copy UDP transmission has since landed: nonempty user payload
          Buffer vectors can be pinned in wire order, checksummed in place as one
          logical concatenation across odd vector boundaries, grouped behind a
          kernel-owned IP/UDP header as DMA vectors, published by reference
          through NetTxBridge and completed only after pin release.
          Copy/segmentation remains the explicit fallback for corked, oversize
          or non-pinning sends. Stream zero-copy still requires
          retransmission-aware pinned scatter storage and remains open.
        - close-cancellation per §2.4: destroyEndpoint cancels in-flight
          operations with Cancelled (26). Destruction also closes the transport
          binding: datagram mailboxes/listeners are removed, while streams become
          endpoint-independent graceful closes. Positive Linger deadlines abort
          still-undrained orphans with a best-effort RST; FIN-WAIT-2 and TIME-WAIT are complete.
        - bind conflicts: (local, port) tuple claims, ReuseAddress sharing,
          listener conflicts, AddressInUse (63).
        - connect completion distinguishes ConnectionRefused (60) /
          Unreachable (62, ICMP hard error in SYN-SENT) / Timeout (25).
        - ICMP hard errors propagate to UDP endpoints: error demux matches
          mailboxes by quoted tuple, the endpoint consumes the error once at
          its next operation (socket-standard take semantics). ReceiveErrorQueue
          admits transient network/host unreachables, time-exceeded and
          family-specific transient subcodes; fatal errors remain
          visible without it and disabling purges a queued transient error.
        - option surface complete as the backend allows: NoDelay, KeepAlive
          (+idle/interval/count), ReuseAddress, Ttl/HopLimit, Broadcast gate,
          MulticastJoin/Leave/Ttl/Loop, ReceiveTimestamps, TcpUserTimeout,
          TypeOfService (DSCP on datagrams and stream paths, live-stream mutation
          included), ReceiveErrorQueue, datagram ReceiveBuffer/SendBuffer,
          stream Linger, BindToInterface, UDP connect, TcpFastOpen. Datagram buffer options
          are byte budgets
          (default 1 MiB, at most 16 MiB) owned by the endpoint from creation, so
          pre-bind values persist through bind; ReceiveErrorQueue has the same
          lifecycle. Receive counts payload bytes; send counts wire bytes held in
          egress or cork state. Stream buffer resizing stays Unsupported honestly —
          window scaling is fixed at handshake and resizing is mechanism the backend
          lacks; DualStack likewise (no mechanism). Raw/ICMP endpoint objects have
          since landed as system-only copy taps gated by tessera.network.raw.
          TcpFastOpen is pre-handshake
          option 20: last-set wins on unbound endpoints, enabled listeners use
          composition-supplied rotating cookie keys, and active connects request or
          replay cookies through a bounded exact-remote worker cache. EndpointSend
          still has no pre-connect SYN-payload semantics; explicit SYN data remains
          a transport-mechanism argument only.

        Update at sequence 699 — readiness and cancellation closed:

        - endpointSignals(koid) computes §3.4 READABLE/WRITABLE/peerClosed from
          live state: listeners readable on queued promotions (proven to queue
          before any accept posts), streams readable on data or end-of-stream
          (including read shutdown, which is local end-of-stream), writable
          exactly when write() would accept, datagrams readable on queued
          messages; terminal stream states raise peerClosed.
        - the pass loop renders transitions automatically through the
          signalSink hook — object-layer integration applies them to headers
          with updateSignals; the worker never touches object headers.
          waitAsync consumers are thereby served: the signal model is the
          spec's entire readiness mechanism.
        - Port.cancel(port, key) integration surface: operations carry their
          (port, key), cancelOperations matches exactly and completes
          Cancelled once, non-matching keys untouched.
        - ephemeral connect tuples are real claims with scanning allocation;
          conflicts return AddressInUse.
        - MulticastLoop enforced on looped copies (the looped signal threaded
          through demux — wire frames never suppressed); multicast datagrams
          replicate to every joined endpoint; ICMP errors never answer
          multicast or broadcast destinations per RFC 1122 §3.2.2.
        - send after write shutdown completes PeerClosed instead of pending
          forever (data after FIN is forbidden).
        - UDP-connected endpoints expose the peer tuple and Connected state
          in EndpointInfo.

        Update after the scalability pass: readiness rendering is now
        event-invalidated end to end (NET-016). NetPump records typed
        connection/listener/session/datagram/raw invalidations at mutation
        points; NetWorker reverse-indexes those objects to endpoint koids,
        accounts operation polling and explicit mutations, and recomputes only
        dirty endpoints after the pass settles. The endpoint-table benchmark now
        runs with a signal sink installed, so quiet-pass cost is proven
        independent of unrelated endpoint count.

        REMAINING (updated at sequence 15502 — the two items below were the last
        open pieces of their kind and both landed since this note was first
        written):

        - ~~tarwind/kernel registration~~ LANDED: `CallContext` in tarwin-hosted's
          TarwindKernel is an `EndpointCallContext` (EndpointRegistration.swift),
          `KernelCalls` composes `EndpointSyncCalls`, the kernel run loop drives
          `networkWorker.runPass` with loopback reinjection, the signal sink
          notifies object headers, and endpoint destruction reaches
          `networkWorker.destroyEndpoint`.
        - ~~stream zero-copy~~ LANDED: `sendStreamReferenced` /
          `withdrawStreamSource` / `publishReferencedStream` keep retransmission-aware
          pinned payload (flights can hold `TcpReference` ranges; withdrawal copies
          what the stream still needs and resets when the memory cannot be read).

        The lane's remaining program is the kernel-profile conversion below.
        """#)

        DocText("Kernel registration survey (sequence 706)").docHeading(1).tocID("kernel-registration-survey-sequence-706")

        DocMarkdown(#"""
        Registration target located: `tessera-packages/tessera/build/tarwin-hosted`
        (TarwindKernel, macOS-hosted kernel composition). Findings:

        - `Sources/TarwindKernel/Calls.swift` is the syscall registration point:
          `KernelCalls` composes HandleCalls, EventCalls, ChannelCreate/Write/Receive,
          TimeCalls, ObjectWait/SplitWait through `dispatchCall`. Endpoint providers
          are NOT yet composed there. `CallContext` already implements the exact
          surface EndpointCallContext needs: process memory spans (`readWords`/
          `writeWords`/`process.span`), `withWriter`/`withRead` handle-table access,
          object-header minting (`newHeader`/`dropCreator`), and blocked-call
          continuations (`change(.block)` → PendingCall with optional timer).
        - `Sources/TarwindKernel/Network.swift` is the existing hosted network
          shortcut (H4): one BSD socket per endpoint, readiness through object-header
          signals with the same bit layout (readable=1, writable=2, closed=4) the
          worker's `endpointSignals` computes. Registration must decide how the
          native NetWorker stack and the BSD-socket shortcut coexist or replace.
        - Everything the provider seam needs exists kernel-side; the missing piece is
          an EndpointCallContext adapter over CallContext plus composition of
          EndpointSyncCalls/EndpointAsyncCalls into KernelCalls, a NetWorker pass
          driver in the kernel run loop, and signal-sink → `notify(header)` wiring.

        Workspace blocker: `tessera-packages/tessera` is outside the storage-net
        workspace scope, and newly mounted workspaces do not materialize under the
        Linux cairnd (empty root even after daemon restart). Reading via `cairn cat`
        works; writing kernel-side files requires a workspace that can fetch
        `tessera-packages/tessera/build` — needs host/orchestrator attention or a
        working mount.
        """#)

        DocText("Kernel-profile conversion program (sequence 15502)").docHeading(1).tocID("kernel-profile-conversion-program-sequence-15502")

        DocMarkdown(#"""
        The lane's remaining implementation work: `conformance/check-embedded.sh`
        compiles the whole module, so until every file converts, tarwin-net is not
        in the kernel image. Everything else — wire protocols, endpoint surface,
        zero-copy, policy, tunnels, filters, driver bridges — is implemented. The
        conversion is this program, in this order; each step is one changeset with
        `check-kernel-profile.sh` naming the converted file.
        """#)

        DocText("Step 1: TcpConnection (the keystone, already shape-clean)").docHeading(2).tocID("step-1-tcpconnection-the-keystone-already-shape-clean")

        DocMarkdown(#"""
        `TcpConnection.swift` passes the shape grep today; it is blocked only by
        its storage reaching the growing wrappers in LegacyArrayForms. Facts that
        make fixed-capacity conversion exact rather than a regression:

        - **Output/flight byte storage is already bounded by the send budget.**
          Write admission enforces `output.count + deferred + committedPayload ≤
          sendBufferLimit`, and flights partition committed sequence space exactly,
          so the output ring's owned bytes plus the flight ring's owned bytes never
          exceed `sendBufferLimit`. Sizing each ring's byte storage at the
          connection's send budget is exact in the worst case and wasteful by at
          most one budget in sum; a single shared byte arena of `sendBufferLimit`
          words for both rings is the tight form, but separate fixed rings are the
          smaller diff and the arena is a later refinement.
        - **Reference records need a cap, with copy fallback.** Today the hosted
          rings grow reference records without bound. Worst-case references are
          one per payload byte (one-byte pins), which is not a usable bound. The
          conversion fixes a per-connection reference capacity (32 records) and
          any zero-copy write or retransmission that cannot record its reference
          takes the already-implemented copy path — pinned sends already fall back
          when pinning fails, so this is the same honest shape, never new behavior.
        - **Receive storage is already fixed**: `TcpReceiveWindow` allocates the
          ring once at creation (`capacity` = receiveBytes) with `maxGaps` = 16 run
          words. The conversion is only a move of ownership, no semantic change.
        - **~~`TcpSegmentScratch` grows~~ FIXED (NET-109).** The scratch is fixed
          at connection creation from the largest emission the path can request:
          maximum IP/TCP header plus the largest of the path MSS, the conservative
          Fast Open SYN payload and a segmentation superframe's payload. Emission
          never exceeds it because writes clip to MSS or the frame cap and option
          space is bounded.
        - **Flight records need a count cap, and the cap is backpressure, never
          failure.** One-byte writes with NoDelay can make flights arbitrarily
          small, so a byte budget alone does not bound the record count. The
          conversion caps flight records per connection (128: at MSS granularity
          that is 187 KB in flight, beyond the default 1 MiB send budget's useful
          window at any bandwidth-delay product the budget serves). When the
          records are full the connection simply does not emit further segments
          until acknowledgments free some — exactly the backpressure a full send
          buffer already applies, and deadlock-free because records exist only for
          unacked flights, so outstanding records guarantee an acknowledgment or a
          retransmission timeout that frees them. The hosted unbounded growth has
          the same worst-case memory lazily; the kernel form makes it fixed.
        - **Byte storage sizes exactly at the send budget per ring.** Output owned
          bytes plus flight owned bytes never exceed `sendBufferLimit` together,
          but either can independently approach it (everything written and unacked
          versus nothing written yet), so each ring's byte storage is the budget;
          the sum overprovisions by at most one budget and a shared arena is a
          later refinement, not a first-conversion risk.
        - **SYN/FIN control units and `deferred` are already inline.**

        Design: connection storage becomes one owner-supplied slab whose layout
        derives from (sendBudget, receiveBytes) at creation: receive ring bytes +
        16 run words, output ring bytes + record words, flight ring bytes + record
        words, scratch bytes, reference-hold words. `TcpConnection` becomes a view
        over that slab beside its existing inline state; `ConnectionTable` slots
        carry slabs sized by a uniform per-connection budget the table is created
        with (composition decision: the kernel sizes the connection table once,
        per-slot memory is uniform — a connection whose creation parameters exceed
        the slot budget is refused at connect/listen-promote time, which the worker
        already knows how to refuse).

        Conversion order inside the file, each step compile-verified against the
        kernel-profile list plus its forms:
        1. `rx`: TcpReceiveWindow → TcpReassembly over slab bytes/runs — LANDED
           (NET-105): `TcpReceiveSlab` holds the core over memory fixed at
           creation, the SYN-SENT placeholder window reforms in the same memory
           when the handshake answer fixes scaling and base, and the hosted
           array-owning `TcpReceiveWindow` remains only for tests. The memory is
           the connection's own until the output and flight sides join it, when
           the whole slab becomes owner-supplied.
        2. `output`: TcpOutputQueue → TcpOutputRing over slab — LANDED
           (NET-107): `TcpOutputSlab` holds the ring's bytes and range records
           over memory fixed at creation, sized to the endpoint-standard initial
           send budget and `TcpConnectionLayout.referenceRecords` ranges. The
           budget still moves inside the memory through `setSendBufferLimit` but
           never past it — occupancy admission cannot honestly exceed memory that
           does not grow — and the endpoint option refuses a larger budget when
           it is set rather than storing a value connect cannot honour. A
           referenced write that finds every range record taken is refused before
           anything commits, which the send path answers by copying. A withdrawal
           owing more memory than the byte ring has is refused rather than
           silently truncated, the same answer unreadable memory already produced;
           the caller resets the connection either way. The growing
           `TcpOutputQueue` is retired.
        3. `flights`: TcpFlightQueue → TcpFlightRing over slab — LANDED
           (NET-108): `TcpFlightSlab` holds the ring's records and owned payload
           bytes over memory fixed at creation, sized to the layout's 128 records
           and the endpoint-standard initial send budget. A full record ring is
           probed before first-transmission publication, so refusal commits no
           sequence space and simply leaves output for a later pump; ordinary and
           TSO emission are both atomic at that boundary. Acknowledgments free
           records, so this is backpressure rather than failure. `writableBytes`
           and TSO emission both account for the records still free, so readiness
           remains exactly what a write would accept. The connection no longer
           reaches the growing `TcpFlightQueue`; deleting that dead hosted wrapper
           is part of the later LegacyArrayForms retirement.
        4. `referenceHolds`: → TcpReferenceHolds over slab words — LANDED
           (NET-106): `TcpReferenceHoldSlab` holds the table over words fixed at
           creation at the layout's own `holdRecords` capacity. A full table
           refuses a further referenced write, which the zero-copy send path
           already answers by copying; records free as bytes are acknowledged or
           sources withdraw. The growing `TcpReferenceHoldQueue` is retired.
        5. `segmentRoom`: fixed inline scratch — LANDED (NET-109):
           `TcpSegmentScratchSlab` is memory fixed at connection creation, sized
           from the path to the largest emission request the sending path can make
           (the maximum IP/TCP header plus the largest of path MSS, conservative Fast
           Open SYN payload and segmentation-superframe payload). It never grows;
           a request beyond it is a sizing proof failure, and the hosted growing
           `TcpSegmentScratch` wrapper is retired.
        6. ~~The multipath plane has growing queues of its own — `mpMappings`
           (MpMappingQueue) and `mpEvents` (MpSubflowEventQueue) — which need the
           same slab treatment~~ LANDED (NET-110): `MpMappingSlab` holds the
           subflow's bound mappings over words fixed at creation at the layout's
           `mappingRecords` (128, one per first-transmission flight record —
           acknowledgments free mappings with the flights they rode, so a full
           ring is the same backpressure a full flight ring is, and first
           transmissions probe it before committing sequence space). A session
           scheduler that cannot assign a chunk holds it, exactly the
           backpressure the owner-supplied layout means. `MpSubflowEventSlab`
           holds the subflow's reports for its session over words fixed at
           creation at the layout's `mpEventCapacity`, sized to several undrained
           input passes; composition drains after every pass, so a full ring
           means the session has stopped reading a subflow it must treat as
           failed, and the refused fact is dropped. `TcpConnectionLayout` grows
           the `mappingWords` and `eventWords` sections in the same NET-104
           shape. The growing `MpMappingQueue`/`MpSubflowEventQueue` wrappers no
           longer reach the connection; deleting them is part of the later
           LegacyArrayForms retirement.
        7. Array-form emission/input adapters in LegacyArrayForms stay hosted —
           the kernel profile speaks `TcpEmission`/`TcpArrival` directly, which
           the file already does internally.

        Step 1 storage migration LANDED (NET-111): the slab is owner-supplied end
        to end. Every slab structure (`TcpOutputSlab`, `TcpFlightSlab`,
        `TcpReferenceHoldSlab`, `TcpSegmentScratchSlab`, `TcpReceiveSlab`,
        `MpMappingSlab`, `MpSubflowEventSlab`) attaches caller memory instead of
        allocating; `TcpConnection` takes `slabWords`/`slabBytes` plus an
        ownership flag in its primitive initializers, sizes them against
        `TcpConnectionLayout` (which grows `planeWords`, 32 run words for the
        capacity-zero multipath receive plane the connection carries inline as
        `MpConnectionPlane`), and deallocates only what it owns. Hosted
        allocation moves to `TcpConnectionHosted.swift`, deliberately outside
        the kernel-profile list: the two initializers the hosted surface
        answers validate exactly what the primitive initializers validate,
        allocate the layout's memory and delegate with `ownsSlab: true`. A
        creation returning nil touches nothing. Variadic `min`/`max` nests and
        interpolated precondition messages — both silent array machinery — are
        out of the file. `MpHandshake`/`MpJoinHandshake` answer
        `ackOptionOwed` without reaching the acknowledging body.

        NET-112 closes the string-literal class in the kernel profile. Assertion
        messages are ordinary `String`s even when their owner-invariant conditions
        always hold, and their construction machinery can be instantiated before
        dead-code elimination. Every compiled kernel-profile file now
        spells no string literal at all; a failed owner invariant still traps with
        file and line, and `check-kernel-profile.sh` rejects string literals beside
        its existing collection/class shape check. The hosted surface keeps exactly
        the same observable behavior because these messages are unreachable unless
        the owner has already violated memory or ordering invariants.

        Step 1 closure LANDED (NET-113): `TcpConnection` is in the compiled list.
        Under the current toolchain the `-no-allocations` diagnostics are exact
        capture-box reports with file and line rather than the `<unknown>:0`
        instantiation liveness the earlier probe chased, and they named real
        heap traffic the optimizer had merely been trusted to eliminate: a
        nested function capturing mutable state boxes that state on the heap.
        `RssKey.hash` absorbed bytes through a nested function capturing the
        sliding window, bit position and result; `TcpConnection.nextDeadline`
        folded candidate deadlines through one capturing its accumulator. Both
        are capture-free now — the sliding-window step is a method taking the
        state `inout`, the deadline fold a free function — so the profile does
        not allocate by construction rather than by optimization luck. With
        those two rewrites the full set including `TcpConnection` compiles
        allocation-free for all three targets and the shaped-list machinery is
        retired from the check.

        Step 2 opens with the listener converted (NET-114). Backlog memory is
        owner business: the primitive listener formats its half-open and
        join-reset tables in caller-supplied words under owner-drawn hash keys,
        while the hosted form allocates exactly the measured storage outside the
        profile and lets the listener release it. Promotion memory is owner
        business too, so `TcpListener.inputPromoting` takes the connection
        factory as a nonescaping composition argument rather than allocating a
        connection itself. The factory is where a converted connection table
        will place the promoted stream's slab. Fast Open authority is the same
        kind of owner policy: `TcpFastOpenAuthority` is just the issue/valid
        operations over key
        material composition owns, while the array-keyed cookie authority and
        its adapter stay hosted. `TcpListenerHosted.swift` keeps the old hosted
        surface by making exact backlog storage and one slab per connection
        through the hosted `TcpConnection` initializers. A factory that cannot
        supply memory answers nil
        before anything commits: an ordinary handshake remains half-open and
        the completing ACK can be retried, while Fast Open promotion memory is
        committed before the SYN/ACK so the peer is never answered into a
        half-established connection. The checker compiles `TcpListener`
        allocation-free for all three targets.
        """#)

        DocText("Step 2: the pump and worker object graph").docHeading(2).tocID("step-2-the-pump-and-worker-object-graph")

        DocMarkdown(#"""
        Connection object and slab placement LANDED (NET-115/NET-116):
        `TcpConnectionObjectTable` formats one aligned object slot per `FlowTable`
        slot in owner memory and lends every slot a uniform slab laid out by
        `TcpConnectionLayout`. Its active and passive creation operations use the
        slab of the exact slot the next insertion will take; a creation whose
        receive or emission sizing exceeds that uniform layout answers nil before
        touching table state. One owner state word per slab keeps that memory lent
        until the connection over it ends, so moving a connection out of its object
        slot never lets a later creation alias its live rings. The hosted
        `ConnectionTable` allocates object bytes, slab storage and flow-index words
        once at capacity. NetPump's joined
        subflows and listener promotions and NetWorker's active opens now create
        on that memory, so the pump's connection-creation paths make no
        per-connection object box or slab allocation. Direct hosted insertion of a
        connection over equivalent external owner memory remains supported while
        the rest of the owner graph converts.

        NetPump (2846 lines), NetWorker (3440), UdpMailbox/TcpService/MpPipe
        hosted forms: same treatment, table forms first (most already exist:
        AcceptQueue, MessageRing, DatagramEgress, MpMappingRing…). The listener
        is converted and its factory is now table memory; what remains is the
        owner graph above the connection table. Endpoint syscall providers
        (EndpointCalls 1778 lines) convert last: their copyIn/copyOut surface is
        inherently span-based in the kernel (NET-096 direction), the hosted array
        adapters remain hosted.

        NET-117 fixes two queueing facts before that conversion reaches the
        worker: promotion memory is exact rather than lazily unbounded (the
        worker accept queue is sized once at connection-table capacity because
        every unaccepted promotion occupies one of those slots), and loopback
        reinjection drains through a head cursor so a burst costs the frames in
        it rather than shifting the remainder behind every frame. The hosted
        arrays remain hosted; their capacities and work order are now the shapes
        the owner-supplied forms must preserve.

        NET-118 removes the transmit bridge's parallel hosted queue machinery.
        `NetTxBridge` remains the worker's hosted object, but only as the owner
        of the storage plus endpoint attribution and release-callback adaptation;
        publication, pool backpressure, paced fair-queue dispatch, recovery and
        pin completion are the converted `TxBridge`. Scatter vectors are lent
        through an explicit owner scope in that form, closing the lifetime hole a
        returned buffer pointer could not express, while the hosted array surface
        adapts to it without changing worker-visible backpressure or completion
        behavior.

        NET-119 converts the raw/ICMP mailbox mechanism. `RawMailboxCore` formats
        its `MessageRing` in owner-supplied word and byte memory fixed before the
        mailbox exists, with the array endpoint object and its allocation moved
        to `RawEndpointHosted.swift`. ReceiveBuffer is therefore memory geometry
        as well as admission policy: a pre-bind value sizes the mailbox before
        binding, later mutation may shrink and grow inside that fixed memory, and
        a live increase beyond it is refused when the option is set rather than
        stored for admission to misreport. The checker compiles `RawEndpoint`
        allocation-free for all three targets.

        NET-120 converts the UDP mailbox mechanism. `UdpMailboxCore` formats one
        `MessageRing`, one `DirectReceiveList`, one `DatagramEgressRing` and the
        endpoint's fixed multicast membership in owner-supplied words, with
        receive payload, complete egress packet and cork bytes in fixed owner
        memory. The direct-fill ring carries only tokens and outcomes; the owner
        supplies the memory write when input selects a token, so no closure or
        process-memory object enters the kernel mechanism. Buffer options are
        memory geometry as in the raw mailbox: configured pre-bind values size
        the hosted mailbox before binding, later mutation may move inside that
        memory, and a live increase beyond it is refused when set. Cork memory is
        explicit because accepted MSG_MORE fragments are endpoint state even
        before route resolution; zero cork memory honestly makes corking
        unavailable. `UdpMailboxHosted.swift` keeps the endpoint object, array
        binding facade, direct-write closures and hosted packet copies outside
        the profile. The checker compiles `UdpMailbox` allocation-free for all
        three targets.

        NET-121 converts the Ethernet link mechanism. `EthernetLinkCore` formats
        the keyed pending-next-hop index, per-hop packet queues, destination-
        unreachable ring, input tag-removal scratch and output framing scratch in
        owner-supplied word and byte memory fixed before the link exists. Each
        held packet has a slot of the owner's configured packet size (the hosted
        default covers the largest ordinary non-jumbogram IP packet), so packet-
        count admission is exact memory geometry rather than lazy allocation.
        Route state is the owner-supplied route table and
        neighbor runtimes remain composition-owned behind a synchronous access
        protocol, making interface attachment and detach explicit memory/lifetime
        policy rather than object growth in the mechanism. `EthernetLinkHosted.swift`
        keeps the class facade, runtime array, link allocations and packet copies
        outside the kernel profile. The checker compiles `EthernetLink`
        allocation-free for all three targets.

        NET-122 opens the multipath pipe conversion with its reassembly memory.
        `MpReadableRing` holds the session's ordered receive output — the bytes
        `MpPipe.read`/`peek` hand the endpoint — over owner memory fixed at pipe
        creation, sized to the initial receive budget. Receive memory geometry is
        therefore exact: wire admission already charges every incoming mapping
        against the budget before it enters the session plane, the budget never
        exceeds the ring storage, and the emission into the ring is a proof rather
        than a growth operation. Fast Open adoption preflights the destructive
        prefix transfer against the ring's room before anything commits, so owner
        memory smaller than the negotiated subflow capacity refuses adoption
        intact instead of losing bytes mid-transfer. `adoptReceiveBufferLimit`
        answers false when the fixed memory cannot honor the adopted capacity:
        the smaller current budget stays in force, which is safe because
        unadmitted bytes simply remain inside the subflow receive window under
        ordinary flow control. `MpReadableStore` is the intermediate hosted owner
        of the storage; when the rest of the pipe converts, that memory becomes
        the composition owner's supply exactly as the mailbox conversions did.
        The checker compiles `MpReadable` allocation-free for all three targets.
        The conversion also ends the array's quadratic head removal: reads now
        advance a cursor rather than shifting every retained byte.

        NET-123 continues the pipe conversion with its subflow registry. The
        RFC 8684 §3.7 integrity machines — which subflows the session carries
        and the fallback decision each has reached — move from a growing
        dictionary into `MpIntegrityTable`, fixed owner-supplied word memory
        formatted at pipe creation. One entry is two words (the subflow's id and
        its machine's scalar decisions), found by walking the entries exactly as
        the coupled scheduler's flight words are walked, and the machine is
        reconstructed for mutation and carried back rather than living outside
        the memory. A full table refuses a further registration: the refusal is
        memory geometry like the connection table's slots, so `addSubflow`
        answers false before the scheduler or any pipe state changes, and the
        pump refuses the join before anything binds — the peer's handshake
        simply never completes, exactly as a full connection table refuses a
        connection. Re-registration of a live id restarts its machine without
        consuming a further entry, exactly as overwriting the dictionary entry
        did. `MpIntegrityStore` is the intermediate hosted owner (32 subflows,
        single-digit counts being what sessions carry in practice); when the
        rest of the pipe converts, that memory becomes the composition owner's
        supply exactly as the mailbox conversions did. The checker compiles
        `MpSubflowStates` allocation-free for all three targets.

        NET-124 converts the pipe's send-plane ownership. `MpPipe` no longer
        reaches the growing `MpScheduler` array wrapper: its scheduler is
        `MpSendSchedule` over memory fixed at pipe creation in
        `MpPipeSchedulerHosted.swift` — one byte ring of the plain-stream output
        capacity, chunk words for 1024 issued mappings, coupled-path and flight
        storage for the same 32 subflows the integrity table holds, plus a fixed
        index for backup markings made before registration. The hosted owner is
        still intermediate exactly as in NET-122/123; when the pipe layout exists,
        that memory becomes owner supply rather than per-pipe allocation. Send
        memory geometry is now honest at the endpoint boundary: a session
        SendBuffer cannot grow beyond the fixed plain-stream output memory, which
        is already the worker's stream-option ceiling. A full chunk list refuses
        fresh assignment until subflow and data acknowledgments free entries,
        the same deadlock-free backpressure shape as the TCP flight ring. Pending
        first-transmission assignments now hold `PacketBytes` views of the send
        ring instead of copying each slice into an array: the stream cannot reuse
        those bytes until every covering chunk is subflow-acknowledged and the
        data acknowledgment passes them, and an unpublished assignment cannot
        already carry that subflow acknowledgment, so the view is valid for
        exactly its service lifetime. Scheduler wire semantics
        are unchanged; segmentation still sizes to the subflow's writable
        allowance and shortening returns the tail to the same fixed stream. TFO
        adoption no longer copies the scheduler value as a transaction — copies
        share the fixed memory — so its failure path returns the unpublished
        assignment and rewinds the never-observed tail before reporting refusal.

        NET-125 converts the pipe's receive-plane ownership. `MpPipe` no longer
        reaches the growing `MpReceivePlane` array wrapper: its reassembly core is
        `MpReceiveStream` over memory fixed at pipe creation in
        `MpPipeReceiveHosted.swift` — one byte ring of the creation receive-memory
        geometry and the same 32 run words the growing plane used. The hosted
        owner is still intermediate exactly as in NET-122/123/124; when the pipe
        layout exists, that memory becomes owner supply rather than per-pipe
        allocation. Receive memory geometry is now honest end to end: ordered
        bytes wait in the fixed readable ring, out-of-order bytes wait in this
        fixed reassembly ring, and admission charges their sum against the
        session ReceiveBuffer before a mapping leaves the subflow window. A
        mapping beyond the position-indexed window is still dropped whole for
        connection-level retransmission; fixed creation memory must not widen the
        window negotiated by the first subflow. Adoption therefore narrows the
        stream's position-indexed capacity inside the creation memory before any
        input touches it, while refusing both growth beyond that memory and late
        resizing that would rewrite live reassembly state. The array emission
        surface remains only a hosted adapter at the pipe boundary: emitted
        pieces are copied synchronously into the readable ring while held bytes
        never leave the fixed storage. With this conversion neither data plane of
        `MpPipe` reaches a growing array wrapper; `MpSendPlane`, `MpReceivePlane`
        and `MpScheduler` remain hosted test bridges in `LegacyArrayForms.swift`.

        NET-126 continues the pipe conversion with pending first-transmission
        service state. The old dictionary held a tuple for every subflow whose
        assignment had been consumed from the scheduler but not yet written whole
        into TCP output. `MpPendingTable` replaces it with fixed owner-supplied
        words formatted at pipe creation: one entry per subflow the integrity
        registry can hold, carrying the subflow id, mapping data-sequence position,
        payload length, DATA_FIN bit and installation bit. The table cannot fill
        in correct pipe geometry because service holds at most one entry per live
        subflow and every removal path drops the entry before the id can be reused;
        that bound is now explicit memory rather than lazy dictionary growth.

        The entries deliberately do not store payload copies or raw pointers.
        `MpSendStream.payloadView` validates a mapping against the issued chunk
        words and the unfreed ring prefix, then lends the same bytes `schedule`
        originally returned. This is exact lifetime discipline rather than a
        semantic change: a pending assignment cannot already have completed its
        subflow acknowledgment, and even once acknowledged later the both-levels
        rule prevents reuse before data acknowledgment, so service-held bytes are
        stable while their entry exists. Shortening an unpublished assignment now
        rewrites the fixed mapping entry and re-lends the shortened ring view
        instead of slicing a retained pointer. Removal before scheduler failure
        reinjection remains the ordering invariant. `MpPendingStore` is the
        intermediate hosted owner exactly as in NET-122 through NET-125; when the
        pipe layout exists its words become composition owner supply. The checker
        compiles `MpPending` allocation-free for all three targets.

        NET-127 continues the pipe conversion with the per-subflow fact
        registries. The old dictionaries and sets held the retryable reset
        obligations (middlebox interference, DSS-format violation, peer and local
        fast-close, fallback and withdrawal), the MP_FAIL checksum-fallback
        exchanges, the removal-probe machines, the reverse-fail acknowledgments
        and the address-id associations, keyed by subflow id. `MpSubflowFacts`
        replaces all of them with fixed owner-supplied words formatted at pipe
        creation: one ten-word entry per subflow the integrity registry can hold,
        carrying the id, the obligation bits and the exact exchange state — fail
        DSN, deadlines, intervals, probe attempts and activity generation — that
        the wire protocol retries. An entry exists exactly while its subflow is
        registered: insertion happens in `addSubflow` beside the integrity
        registration, removal drops every fact before the id can be reused, and
        the capacity matches the registry's, so the table cannot fill in correct
        pipe geometry; insertion failure is owner-memory corruption rather than
        wire pressure. Wire-visible behavior is unchanged: the same obligations
        retry at the same service points with the same backoff arithmetic, the
        probe's activity generation still cancels closure when a valid response
        arrives, and the peer/local address ids still drive withdrawal closures
        and removal probes. What remains hosted in the pipe is the typed control
        FIFO and the address-echo queue — wire-order data for the composition,
        not per-subflow mechanism state. `MpFactsStore` is the intermediate
        hosted owner exactly as in NET-122 through NET-126; the checker compiles
        `MpFacts` allocation-free for all three targets.

        NET-128 finishes the pipe's hosted memory conversion with the two
        wire-order composition FIFOs. `MpControlQueue` stores typed control
        events directly in fixed owner-supplied words: address addition carries
        the exact `NetAddress` and optional port, removal carries the same packed
        identifier list the wire allows, and reset/fail/fast-close/priority facts
        are bit-packed rather than represented by a growing enum array.
        `MpAddressEchoQueue` stores ADD_ADDR echo obligations as bounded wire
        bodies, deduplicating an identical obligation without moving it. Echo
        publication peeks the first body and drops it only after the subflow
        accepts the write, so egress refusal remains retry rather than loss.
        Fast-close and infinite fallback end multipath address operation and clear
        those obligations rather than letting one now-unpublishable echo block all
        later service behind it.

        The important semantic change is admission before destructive input. A
        subflow control ring is wire evidence already accepted from the peer, so
        `MpPipe` no longer drains it first and then tries to find room. Before
        taking control evidence it conservatively reserves one control-event slot
        for each queued control/reset/checksum/acknowledgment fact plus protocol
        reset fallback, and one echo slot for each queued control option. If the
        pipe surfaces lack that room, the evidence remains in the subflow rings,
        the data acknowledgment is synchronized, and input returns: full owner
        memory is composition backpressure rather than silent loss, reordering or
        growth. `MpControlEventStore` and `MpAddressEchoStore` are the last
        intermediate hosted owners in `MpPipe`; when the pipe layout exists their
        words become composition owner supply. The checker compiles `MpControl`
        allocation-free for all three targets.

        NET-129 continues the pipe conversion with its session ownership. `MpPipe`
        no longer retains the growing `MpSession` form: the session's keys, role,
        checksum decision, nonce draws, withdrawal history and live records freeze
        into a `MpSessionTable` over fixed owner words at pipe creation, held by the
        `MpPipeSessionStore` intermediate hosted owner exactly as in NET-122 through
        NET-128. The capacity is memory geometry — four records per subflow the
        integrity registry admits, covering the subflow record itself plus the
        target, observed and advertised history its peer identifier carries, because
        attachment replaces the oldest same-identifier record before needing more —
        so correct pipe operation never reaches the full state, and what does not
        fit is refused exactly as the table specifies rather than lazily grown into.
        Pipe adoption happens at session birth, where the growing form holds the
        initial local address at most, so freezing is exact. The pipe session now
        exposes typed fixed-memory traversal (`forEachSubflow`,
        `forEachObservedPeerAddress`, `forEachAdvertisedPeerAddress`) as its
        mechanism surface. The array-rendered queries (`subflows`,
        `observedPeerAddresses`, `advertisedPeerAddresses`) are hosted adapters in
        `MpPipeHosted.swift` over those traversals, so hosted composition sees no
        API change. When the pipe layout exists the session words become
        composition owner supply like every other pipe store.

        NET-130 completes the pipe's memory ownership: `MpPipeLayout` measures one
        words buffer, one bytes buffer and typed coupled-path storage for ordered
        output, send and receive rings, scheduler indexes and flights, receive runs,
        session records, integrity registration, pending assignments, fact entries,
        control events and address echoes. The layout-taking `MpPipe` initializer
        formats every mechanism in those owner slices. The independent intermediate
        stores are gone; `MpPipeMemoryOwner` only backs the hosted convenience
        initializer by allocating exactly that measured image, while kernel
        composition can supply the image directly. The layout itself is in the
        kernel-profile compiled set, keeping its measurement and slicing contract
        allocation-free. No pipe wire state allocates behind the owner.

        The first hosted-control separation after NET-130 was the explicit endpoint
        surface. Kernel composition can write contiguous caller memory through
        `write(_: PacketBytes)`, copy the ordered receive prefix straight into
        caller memory with `read(upTo:into:)` or `peek(upTo:into:)`, and drain
        control evidence as fixed `MpControlEvent` values with `takeControl()`.
        The array-valued control event enum, event renderer, `drainControl` and
        array read/peek conveniences live in `MpPipeHosted.swift`; they consume
        those primitives rather than holding independent mechanism state.

        The pipe-local subflow-service conversion is now explicit as well. Inbound
        control options leave subflow event storage as fixed inline `MpControlBody`
        values, ADD_ADDR echoes encode through that same inline body before entering
        the fixed echo queue, local withdrawal scans use fixed REMOVE_ADDR and
        subflow-list values rather than sets, and session queries traverse typed
        fixed tuples. Inbound mappings feed `MpPipeReceivePlane` as `PacketBytes`
        pieces directly from the subflow receive ring; a ring wrap becomes adjacent
        sequence positions instead of an array copy, and ordered output appends
        straight into the fixed endpoint ring. The receive-plane wrapper is in the
        kernel-profile compiled set.

        NET-131 closes the pipe object/lifetime separation. `MpPipe` and the
        pipe-facing fixed scheduler are now in the kernel-profile compiled set.
        Their Embedded shape carries no `MpPipeMemoryOwner` reference and has no
        owner-allocating constructor: composition formats memory with
        `MpPipeLayout` and calls the layout-taking initializer directly. The
        compatibility constructor remains only in non-Embedded hosted compilation
        for tests and legacy direct callers; `NetPump` no longer uses it. Its
        `SessionBox` allocates the measured image and retains that owner beside
        the pipe, which is exactly the split a kernel owner graph follows even
        though the pump itself is still hosted dictionary/array composition.

        The last array copy in pipe adoption is gone as well. `MpSendStream` and
        `MpSendSchedule` accept a logical payload in two adjacent `PacketBytes`
        pieces with the same all-or-none admission and sequence-range accounting
        as one contiguous write. Fast Open adoption therefore moves an
        unacknowledged SYN suffix straight from the TCP flight's possibly wrapped
        fixed storage into the pipe send ring, and accepted prefix bytes move
        straight into the fixed readable ring; neither pass renders an array.
        The scheduler's collection-shaped write is now only a hosted adapter in
        `MpPipeHosted.swift` over the fixed primitives. Regression coverage drives
        a split payload across the send ring's wrap and proves a Fast Open suffix
        publishes with exact multipath data-length mapping.

        NET-132 begins the worker owner graph with active Fast Open cookie state.
        `TcpFastOpenCookieTable` holds client cookies in owner-supplied words:
        exact remote family/address/port keys in a half-full open-addressed index,
        cookies inline, expiry removal in lookup, and an intrusive FIFO list for
        update and eviction order. The table is in the kernel-profile compiled set;
        the hosted worker's `TcpFastOpenCookieStore` is only the measured owner of
        its words. This replaces the worker's dictionary plus array order without
        changing wire behavior: cookies remain opaque, exact remote-port identity
        isolates services, plausible implementation expiry prefixes act only as
        hints, foreign cookies survive until FIFO eviction, and a full cache evicts
        the oldest key as composition memory policy. Behavioral parity with the
        former dictionary/FIFO oracle and scale coverage at fixed-table capacity
        land with the mechanism.

        NET-133 converts loopback reinjection ownership. `LoopbackQueue` is a
        fixed-memory FIFO over the converted message-ring primitive: one packet
        slot plus the frame's bytes, with the oldest frame removed only after
        input has finished reading it so a same-pass answer cannot overwrite the
        frame being parsed. NetPump sizes the ring once at creation, NetWorker
        sizes it from the loopback fair queue's sixty-four packets and the largest
        representable link frame, and publication beyond the memory is transmit
        backpressure rather than silent loss or lazy growth. The hosted array
        rendering exists only at the input adapter boundary; the benchmark now
        sizes burst memory explicitly and continues to prove drain cost linear in
        frames drained. The mechanism is in the kernel-profile compiled set.

        NET-134 converts the worker's interface-address inventory. NetWorker no
        longer copies registration inventory into a growing array: it owns one
        `InterfaceAddressList` through `InterfaceAddressStore`, sized to the
        registration's address limit when composed from a registration and to the
        mechanism bound for a directly constructed worker. Replacement is atomic
        at capacity: a list naming too many records is refused before the old
        inventory changes, while duplicate assignment refreshes the same record.
        IPv4/IPv6 source selection, RFC 4443 error-source selection, temporary
        address preference and membership-report source selection traverse the
        fixed list directly, preserving assignment order without per-pass array
        filters.

        NET-135 through NET-139 convert the worker's endpoint ownership edge.
        Endpoint object bindings, reverse endpoint attribution, creation metadata including Background QoS,
        dual-stack listener associations, IPv4 shadow port claims and primary local
        tuple claims are exact-key fixed tables bounded by endpoint admission. A
        dual-stack listener's primary and shadow pump objects no longer rely on
        dictionaries to find one another; a dual-stack IPv4 shadow tuple is one
        scalar wire-order address plus port record rather than a dictionary-owned
        byte array. Primary binding state likewise packs its four- or sixteen-byte
        address, width and port into scalar fixed memory and renders bytes only at
        readback and packet-composition boundaries.
        Destruction, revocation and connected-tuple migration remove those records
        exactly once, so primary and shadow ports neither leak nor release another
        endpoint's ownership. Behavioral coverage is in
        `tests/TarwinNetTests/EndpointTable.swift` and the dual-stack worker tests
        in `tests/TarwinNetTests/NetWorker.swift`.

        NET-140 converts the port-owner indexes themselves.
        `EndpointPortOwnership` holds exact scalar tuple keys, width+port aggregate
        keys, doubly linked per-claim holder nodes and ReuseAddress membership in
        one fixed owner image. Node memory is exactly twice endpoint admission
        because a transport endpoint can own one primary and one dual-stack shadow
        tuple; ReuseAddress memory is bounded by endpoint admission. Exact tuple
        conflict lookup inspects only that tuple and the same-port wildcard chain,
        while wildcard lookup inspects only the same width+port aggregate chain.
        Removal follows the node's back links in both chains instead of scanning
        unrelated addresses, and the open-addressed key indexes use backward-shift
        deletion so repeated bind/destroy churn does not degrade lookup. Raw
        endpoints stay outside transport ownership because they are copy taps whose
        equal tuples deliberately coexist; destroying one uses stable endpoint
        identity rather than revocable binding state, takes its binding record and
        leaves a UDP or TCP claim untouched. Parity coverage uses the
        dictionary-of-sets oracle this replaces, fixed-capacity coverage exercises
        deletion probes at every claim node, and worker coverage keeps the 2,048
        binding wildcard probe on explicit endpoint geometry.

        NET-141 converts the pump's connection-local indexes.
        `PumpConnectionTables` measures session/subflow bindings, pending joins,
        connection token attribution, exact egress-retry membership and the
        multipath adoption FIFO in one fixed owner image bounded by connection-table
        capacity. Exact keyed facts use half-full open addressing with backward-shift
        deletion; retry membership is exact-key scalar memory whose insertion and
        removal do not shift unrelated members, and adoptions preserve FIFO order
        across ring wrap. The hosted pump owns that image once and kernel
        composition measures it directly. Dictionary-oracle churn, removal probes,
        wrap behavior, attachment/move stability and a 1,000-versus-100,000-binding
        lookup benchmark are in `tests/TarwinNetTests/PumpConnectionTables.swift`.

        NET-142 converts listener demultiplexing chains. `PumpListenerChains` holds
        one intrusive node per admitted listener and one head/tail record per active
        port in fixed owner memory. Input therefore walks only listeners on the
        segment's destination port, removal unlinks head, middle or tail nodes
        without scanning unrelated ports, and churn reuses formatted memory without
        probe degradation. Listener admission is explicit pump geometry: worker
        composition sizes the image at twice endpoint admission because a dual-stack
        endpoint may own a primary and shadow listener, while direct hosted use may
        measure another workload. `tryAddListener` honestly returns nil when that
        explicit geometry is full; the non-failing compatibility spelling traps only
        on composition misuse. Churn parity, port isolation, capacity refusal,
        attachment/move stability and the 20,000-listener demux benchmark cover this
        conversion.

        NET-143 converts small endpoint option state. `EndpointOptionStateTable`
        holds one exact-key fixed record per endpoint for pre-handshake TCP options,
        the numbered KeepAlive parameter template, Broadcast, DSCP, HopLimit,
        ReceiveTimestamps, Linger, BindToInterface, stream/datagram/raw buffer
        choices and ReceiveErrorQueue. Presence remains explicit where false, zero
        or the protocol default is itself an application choice; the inline
        `InterfaceName` replaces the dictionary's retained byte array. Pending TCP
        options are canonical last-set-wins fields rather than an append-and-replay
        log, so repeated mutation cannot grow memory, and clearing the last fact
        canonically removes the record. Live stream emission mutation remains
        atomic with the mechanism update, destruction removes every option fact in
        one exact-key removal, and table capacity is the same endpoint-admission
        geometry as object bindings. Round-trip, presence, capacity, oracle-churn,
        move and worker destruction/reuse coverage is in
        `tests/TarwinNetTests/EndpointTable.swift`.

        NET-144 converts pump listener object ownership. `TcpListenerObjectTable`
        places every noncopyable `TcpListener` directly in one aligned fixed object
        slot of owner memory. Beside it, one owner-supplied word image holds a
        free-slot stack, reverse slot-owner facts and an exact-key `WordMap` from
        listener id to slot, so insertion, timer service, input mutation and removal
        probe the exact id rather than a dictionary of class boxes. Listener backlog
        memory keeps the listener mechanism's existing explicit ownership boundary:
        kernel composition supplies fixed half-open and join-reset storage before
        construction, while the hosted compatibility constructor may still own one
        exact allocation. The pump sizes object memory by the same explicit
        simultaneous-listener geometry as NET-142's chains and rolls registration
        back atomically if either image refuses. Removal closes half-open state
        inside the object slot before moving the listener out, and the hosted owner
        deinitializes every live object before releasing table storage. Behavioral
        coverage is in `tests/TarwinNetTests/TcpListenerTable.swift`, including
        mutation across placement, duplicate/capacity atomicity, attachment after
        slot reuse, dictionary-oracle churn, move stability and pump listener
        registration/removal; the existing 20,000-listener demultiplexing benchmark
        now exercises input over this fixed object table.

        NET-145 converts the pump's Background-traffic membership. Connection and
        listener ids already occupy disjoint scalar namespaces, so one fixed
        `PumpTrafficMarks` image bounded by the sum of their object capacities
        replaces the Swift `Set`. Creation, explicit QoS mutation, listener
        inheritance, stream/listener destruction, packet pacing and attribution all
        probe or update the exact id in owner-supplied words. The primitive tests
        cover idempotence, capacity refusal, owner handoff, set-oracle churn and
        move preservation in `tests/TarwinNetTests/PumpTrafficMarks.swift`; hosted
        pump coverage continues through listener registration and QoS mutation.

        What remains outside the kernel profile is the rest of the pump/worker
        owner graph: session object boxes and dictionaries, mailboxes, operation
        queues and hosted compatibility adapters. Connection-local pump indexes,
        listener chains, listener objects, Background membership, pipe memory
        geometry, pipe protocol mechanics, the worker's active Fast Open cookie cache, loopback reinjection
        memory, interface-address inventory, endpoint bindings, reverse attribution,
        creation metadata, dual-stack shadow ownership, endpoint-side primary tuple
        ownership, transport port ownership and small endpoint option state are no
        longer part of that remainder.
        """#)

        DocText("Step 3: retire LegacyArrayForms").docHeading(2).tocID("step-3-retire-legacyarrayforms")

        DocMarkdown(#"""
        When no converted consumer reaches it, the file shrinks to the hosted
        test bridge only. `conformance/check-embedded.sh` passing is the end.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
