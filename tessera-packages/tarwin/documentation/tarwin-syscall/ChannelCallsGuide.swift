import DocKit

/// Conceptual guide to Tarwin channel system calls, including copy-on-write
/// payload transport, serialization and restart behavior.
@DocPage(title: "Tarwin channel system calls", path: "tarwin/syscall/channels")
enum ChannelCallsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Channel calls join three separable mechanisms: the IPC channel's bounded queue and handle-carrying messages, the caller's table and user-memory access, and the machine's serialization policy. The syscall provider must never assume that a handle name is the object, that a user byte span is readable, or that an object-state transition is atomic merely because one provider method is running. Each proof is made explicitly and in the order that preserves ownership.
        """#)

        DocText("Ownership order").docHeading(1).tocID("ownership-order")

        DocText(#"""
        `Channel.create` allocates exactly one channel object for a live caller, initializes both endpoint queues and publishes one name. A full table or exhausted object storage fails before publication. `Channel.write` resolves the endpoint handle with the exact rights, copies the byte prefix and handle names, validates message shape and then enters the writer lock. Handles move only when the queue commits the message; a failed byte copy or shape check moves nothing. `Channel.read` resolves the receiver and copies out only after the queue has produced a complete message shape. `Channel.peek` exposes transport shape without consuming the message.
        """#)

        DocText(#"""
        The distinction matters under concurrency. Channel objects are shared kernel objects while endpoint queues have serialized state. A provider must not use an object-wide lock to make channel operations appear atomic across memory copies, because a user-memory fault can then become a long-lived global stall. The implementation instead performs caller-local copies outside the channel serialization and takes the smallest lock only for queue state and handle movement.
        """#)

        DocText("Copy-on-write payloads").docHeading(1).tocID("copy-on-write")

        DocText(#"""
        Section 16.1 permits a suitably aligned payload of at least one page to be carried by copy-on-write transfer rather than copied byte by byte. `ChannelWriteCalls` makes this decision from the actual user address and byte count with `channelCopyOnWriteEligible`. Zero-length payloads never take the path, because there is no page range to isolate. A byte span crossing its buffer end cannot be repaired by alignment rounding and is rejected before the transfer decision.
        """#)

        DocText(#"""
        Copy-on-write changes the receive contract. The compatibility `ChannelReceiveCalls` intentionally uses the portable copy-only receive overload. A production composition that enables copy-on-write writes must compose a transfer-aware receive implementation such as `LargeChannelReceiveCalls` from tarwin-ipc's large-transfer module, using the same `ChannelPageTransfers` implementation as the writer. If it composes only the compatibility receiver, the copy-on-write message cannot be dequeued correctly. This pairing is a composition invariant rather than an optional performance detail.
        """#)

        DocText(#"""
        The transfer abstraction itself belongs to memory management. It validates and isolates source pages, publishes receiver access and settles retired references. The syscall layer supplies addresses and counts and consumes boolean transfer evidence; it never interprets page-table entries. This keeps channel policy portable across aarch64, x64 and rv64 while allowing each memory composition to implement the architecture's exact protection and invalidation ordering.
        """#)

        DocText("Call semantics and restart").docHeading(1).tocID("call-semantics")

        DocText(#"""
        `Channel.call` has two operand-selected forms. The asynchronous form submits a request with a completion port. The blocking form parks the caller until a reply, deadline expiry, cancellation, peer close or job termination makes the operation terminal. Because handle names are never zero, the port operand itself selects the form; the edge oracle therefore treats the primitive as operand-selected rather than inventing a separate call number.
        """#)

        DocText(#"""
        Exactly-once restart means the parked operation must be represented once in the wait and transaction machinery. A spurious wake re-collects the same operation rather than consuming it or duplicating it. Freeze holds it without completing it. Cancellation ends it with Cancelled only when no reply has already won the race. Timeout and peer close are transport-visible terminal outcomes. These distinctions are behavioral ABI, not implementation details, because user code can observe which error and which handles survived.
        """#)

        DocText("Serialization discipline").docHeading(1).tocID("serialization")

        DocText(#"""
        The `ChannelSerialization` layer is the provider's machine boundary. It exposes focused locks and object lookup without allowing a channel implementation to wander through unrelated scheduler or memory state. Direct handoff in a call can donate or charge CPU state, but it must still use the channel's queue-commit transition as the publication point. A reply that becomes visible before its handles and bytes are committed is a correctness failure even when benchmarks improve.
        """#)

        DocText(#"""
        Scale evidence is therefore about shape preservation under load: many queued messages, capacity refusals, repeated transfer failures and close/cancel races must retain exact ownership and ordering. The important constant is not a particular message size; it is that queue indexing remains bounded by ring geometry, no lookup scans unrelated objects, and provider fast paths do not allocate unbounded kernel memory per user operation.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        The conformance boundary matrix exercises valid and invalid channel calls. Host tests cover ownership movement, peek/read shape, capacity refusal, close notification and restart outcomes. The execution probe covers startup-channel preload and first-entry use. Remaining target evidence is a full production composition in which copy-on-write writes and transfer-aware receives are enabled together and exercised across real page-table isolation.
        """#)
    }
}
