import DocKit

/// Conceptual documentation of Tarwin's kernel-started services: the fixed
/// boot registry of section 6.1, the wiring that orders the early services
/// and attributes their deaths, the privileged startup write and the
/// transactional ownership of every failure edge.
///
/// Converted from the service material of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` and the public
/// documentation of `tarwin-ipc/services` with decisions IP-095 through
/// IP-098, IP-101 and IP-102 of `docs/decisions.md`; the markdown originals
/// remain canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin kernel-started services", path: "tarwin/ipc/services")
enum IPCServices {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 6.1 has the kernel itself start the first services — `tessera.init`, `devicekit.manager`, the boot-device storage drivers — before init exists to start anything. `tarwin-ipc/services` is that machinery: the fixed registry of those services, the ordering and death attribution of their wiring, and the privileged write of the one Startup message a bootstrap channel ever carries. Everything speaks in kernel object identifiers because registration, discovery and death attribution are object-identity operations; a channel write moves handle names out of a source table, whose salted names cannot be chosen to equal those identifiers.
        """#)

        DocText("The registry").docHeading(1).tocID("registry")

        DocText(#"""
        `BootServiceTable` is the kernel's registry of the services it starts itself: bounded fixed storage the composition pins at boot, with three embedded hash chains per slot — by exact service name, by bootstrap peer endpoint koid and by process koid — a free chain and generation-checked withdrawal tokens (decision IP-095). Registration is once per live name; a withdrawn name may register again under a fresh slot generation, because once-per-name-ever cannot be implemented in fixed storage — tombstones would eventually fill it — while a generation-checked withdrawal token makes the reuse safe (decision IP-098).
        """#)

        DocText(#"""
        Registration also refuses a process or endpoint object identifier already held by a live registration as conflicting, independently of duplicate service names (decision IP-101). Endpoint consumption retires reverse discovery exactly once but not object-identity ownership: the consumed end remains on the table's endpoint chain as hidden ownership evidence until withdrawal, so a broken composition cannot wire two services to opposite ends of one bootstrap pair or hand one service's peer end to another.
        """#)

        DocText("The wiring").docHeading(1).tocID("wiring")

        DocText(#"""
        How the early services are wired to one another is boot composition data, not kernel policy (decision IP-096). Each entry of a service's startup message is either a kernel object ordinal — a resource of section 9.4 for init, the root node or the service's own job — or a reference to another early service whose bootstrap peer end the entry's consumer receives. The service-peer entry is how one kernel-started service discovers and reaches another before any broker exists: init's wiring names every other service this way, so init holds a channel to each process it must watch and restart.
        """#)

        DocText(#"""
        The validator refuses duplicate names, out-of-range tags, repeated tags in one service, kind bytes the wire does not define, shared peer ends (one end has exactly one consumer) and reference cycles of any length, not only self-references, through the same bitmask repeated selection the startup order uses, so a validated wiring always orders. Because validation is total, the boot sequence never has to handle a malformed wiring halfway through a partially started service population.
        """#)

        DocText("One service's boot").docHeading(1).tocID("boot")

        DocText(#"""
        One early service's boot sequence is: make the channel pair, install the child end as the process's initial handle, resolve the wiring's entries through the registry, write the startup message through the peer end under the same shape, reserve, preflight and publish ordering as the Launcher's privileged write, and register the service (decision IP-097). The authority of the startup write is trivially true because the kernel mints both ends; the ordering is the Launcher's because a write is a write, and two orderings for the same operation would be two ways to be wrong.
        """#)

        DocText(#"""
        `BootStartupObjectDirectory` is the explicit boundary between object identity and handle names: the composition registers each object pointer with the narrowed rights its wiring may pass, and the startup write mints one fresh staging-table capability for every entry while reserving the write. The channel consumes those ephemeral staging names exactly once; withdrawal closes them all, so a refused batch moves nothing and a repeated object identifier correctly arrives as two independent capabilities to the same object.
        """#)

        DocText("Transactional failure ownership").docHeading(1).tocID("failure")

        DocText(#"""
        Bootstrap channel-pair ownership is transactional to the kernel-held end granularity (decision IP-102). Failure to install the child end closes both ends of the unpublished pair — a bootstrap pair is not yet user-visible, so closing both ends cannot race user code. Resolution failure closes the peer end after nothing is written. A startup-write refusal first restores every endpoint the resolution consumed into discovery, then closes the peer end, because those endpoints moved nothing into the message and must remain available to later early services rather than disappearing with the failed boot step. Registration failure closes the peer end even though the write published into it, because no consumer was ever wired for that end. The child end is never closed after installation: ending the never-started process owns whatever it holds.
        """#)

        DocText("Death and restart").docHeading(1).tocID("death")

        DocText(#"""
        Death attribution is part of the wiring, not an afterthought: the death of a kernel-started service is attributed through the registry's process koid chain, so init learns which service died from the peer close of the exact channel it held to it, and a restarted service registers again under its name once the dead registration is withdrawn. The wiring's service-peer entries are what give init the complete watch list section 30.2 rule 3 requires before any broker or directory service exists.
        """#)

        DocText("Serving synchronously").docHeading(1).tocID("serving")

        DocText(#"""
        The same package owns the production service loop used once a service process has its endpoint. `ServiceLoop` is deliberately transport-independent only at the syscall boundary: in a user process the `ServiceLoopChannel` conformance is the direct adapter over LibTessera's blocking `Service.receive` and waiting `Service.reply`, while kernel-context tests use the same ordering without a second service protocol. The loop validates the Tessera wire header, dispatches only the body and handles to the service implementation, writes the response header itself and makes the reply and the wait for the next request one operation whenever the transport supports IP-082. A transport that cannot fuse the two still runs the same service correctly through a fallback receive.
        """#)

        DocText(#"""
        Header validation is a security boundary rather than a convenience. A message too short to contain a header, a zero transaction, or a message already carrying RESPONSE, ERROR or EVENT is never dispatched as a method and is never trusted for a response identity. Handles it carried have nevertheless moved into the server, so the loop closes them through the transport instead of leaking capabilities in the service's table. Generated RIDL servers implement `ServiceLoopHandler` and own method decoding, request-handle ownership and response-handle production; the loop adds no allocation, ordinal table or second encoding layer to that generated dispatch. Handler output is likewise evidence rather than authority: impossible byte or handle counts, malformed structured errors and generated attempts to own low transport flags are replaced by the exact Unsupported error rather than published as ambiguous wire data, while valid replies can carry explicit protocol-defined high flag bits and valid reply bodies receive the same canonical zero final padding as the user-side encoder.
        """#)

        DocText("The shared service wire codec").docHeading(1).tocID("wire-codec")

        DocText(#"""
        `TarwinIPC`'s `ServiceWireWriter` and `ServiceWireReader` are the fixed-storage implementation of the mechanical wire-format rules of LibTessera section 10.3. They own little-endian scalar order for the wire format's fixed unsigned and two's-complement signed widths, natural alignment inside the eight-byte outer block, canonical zero padding through the final block, counted String/Bytes/Vector prefixes with inline padding, UTF-8 validation and hostile-count bounding, exact Optional presence words, field-order handle array staging with u32 body indexes and the exact sixteen-byte structured Error body. `serviceWireOrdinal` owns the FNV-1a service/method ordinal derivation over the exact slash-separated wire spelling, while the protocol-version helpers compose and split the canonical `YYYYMM` CalVer word without requiring generated code to repeat decimal arithmetic. Generated RIDL code supplies method ordering and protocol bounds; it does not reimplement byte order, padding arithmetic, ordinal derivation, handle-array ordering or truncation checks at every method.
        """#)

        DocText(#"""
        `ServiceWireHeader` is the transport-shaped fixed header used by servers and event endpoints. Its validation distinguishes the four low-bit transport shapes — request, response, error response and one-way event — and enforces the transaction zero or nonzero rule of each. Bits above the defined transport bits remain protocol wire data and are preserved, matching the kernel transaction recognizers; they are not silently reclassified as kernel errors. Bodies decoded with `ServiceWireReader` are slices of the caller's fixed storage: malformed input returns nil and handle indexes are validated against the number of handles the transport actually delivered, so a body cannot name a capability that did not move with the message.
        """#)

        DocText("Calling synchronously").docHeading(1).tocID("client")

        DocText(#"""
        The client half of rule 5 is `ServiceClient`: fixed-storage production machinery generated RIDL clients compose over LibTessera's blocking `Channel.call`. It owns the parts no method generator may reinterpret — writing the fixed request header apart from the transaction, padding the final body block canonically, entering the transport exactly once, matching the response transaction and ordinal against the transaction LibTessera actually sent, rejecting request or event contamination, recognizing exact error replies and preserving protocol-defined version and high flag bits for the generated decoder. Method argument encoding remains generated code through `ServiceClientRequestEncoder`; method result decoding remains generated code over the caller's pinned response buffer.
        """#)

        DocText(#"""
        Ownership is part of the client contract rather than an adapter detail. Transaction freshness belongs to LibTessera's `Channel.call`, including its process-wide atomic source; `ServiceClient` deliberately does not mint a second identifier that the transport would overwrite. If a malformed generated request never enters the channel, its handles have not moved. Once a well-formed call enters the transport, request-handle ownership is exactly the channel's blocking-call contract. A malformed response can nevertheless have moved handles into the client, so the runtime closes them through the transport instead of leaking capabilities or dispatching them as though the message were understood.
        """#)

        DocText("Publishing events").docHeading(1).tocID("events")

        DocText(#"""
        Events are the opposite edge of the same wire contract: a service publishes them as one-way channel messages rather than answers to a transaction. `ServiceEventWriter` owns the shared event header — zero transaction, the service method or event ordinal, EVENT set with RESPONSE and ERROR clear, and the interface version — while generated encoders implement only `ServiceEventBodyEncoder` for the body and handles. Bits above the wire format's transport bits remain available to protocols: writers admit them only as explicit protocol flags and parsed events expose them with the proved routing bits removed. This keeps every service on one interpretation of the event identity instead of letting each generated encoder spell the routing bits independently.
        """#)

        DocText(#"""
        The writer is fixed-storage like the loop: caller-pinned message and handle buffers, no allocation, and no hidden history. Counts returned by a body encoder are evidence rather than authority. A negative or out-of-capacity count is refused before the channel is entered, so malformed generated code cannot publish a truncated or overlong event; valid bodies receive their canonical zero final padding before the ordinary channel-write ownership rules take over exactly. `malformedBody` and `transportFailed` therefore distinguish defects before ownership transfer from real transport refusals after it. The receiving half is `ServiceEventMessage`: it validates exactly the one-way event transport shape before exposing ordinal, version and body, so truncated messages, nonzero transactions and replies or errors marked with EVENT are never dispatched as events by partial-header guesswork.
        """#)

        DocText(#"""
        `ServiceEventReader` is the client-side fixed-storage runtime above that shape validation. Its transport edge belongs to LibTessera's channel pump: the pump consumes ordered channel input, routes replies and ordinary messages to their own consumers and offers this reader only a message already consumed as an event, so listening for events does not silently discard another transaction's reply. The reader validates transport counts and the final eight-byte block boundary, parses only the one-way event header and invokes generated `ServiceEventDispatcher` code synchronously with the padded body and exact handle prefix. The ownership rule is all-or-nothing: a dispatcher that accepts an event takes ownership of the whole delivered handle prefix, even if its schema-driven decode immediately closes handles it does not keep, while a rejected, unknown or malformed event has its whole delivered handle prefix closed through the transport. This makes event-handle cleanup part of the production runtime rather than a repeated generated-code obligation, without adding allocation, buffering or a parallel event protocol.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        The boot chain, death attribution, wiring validation, startup-object and startup-write suites pin the machinery's behavior, including the exact rollback of each failure edge in `EarlyBootTests`. `ServiceLoopTests` pins fused and fallback reply ordering, malformed-input containment, structured error encoding and reply-failure accounting. `ServiceClientTests` pins canonical request spelling, transaction and ordinal matching, exact service-error recognition, malformed-response containment and response-handle cleanup, while `ServiceClientBenchmarkTests` measures flat cost across completed-call history. `ServiceWireCodecTests` pins the worked wire encoding and decoding behavior, malformed scalar/count/handle evidence and flat fixed-width operation cost. `ServiceEventTests` pins event wire identity, exact body/handle publication, receiving-side shape validation and pre-transport malformed-count containment; `ServiceEventReaderTests` pins dispatch identity, rejected and malformed-event handle cleanup, impossible transport-count containment and empty/failed transport edges, while `ServiceLoopBenchmarkTests` and `ServiceEventBenchmarkTests` measure serving, publication and event reception at small and large scale. `ServiceLoopKernelTests` then runs the same production loop over `KernelServiceContext` and the production scheduler edge, proving that the first receive and every later fused reply preserve direct switching rather than degenerating into queued channel traffic. `BootServiceBenchmarkTests` measures registry operations at small and large scale, and the name and table parity suites prove the composition-facing names and the wire names cannot drift apart. `services/check-embedded.sh` compiles the package as freestanding Embedded Swift with allocation disabled for the three targets:
        """#)

        DocCode(#"""
        cd services
        swiftq run swift test -j 2 --filter 'TarwinIPCServicesTests\.BootStartupObject'
        swiftq run swift test -j 2 --filter 'TarwinIPCServicesTests\.EarlyBootTests'
        sh check-embedded.sh
        """#, language: "sh")
    }
}
