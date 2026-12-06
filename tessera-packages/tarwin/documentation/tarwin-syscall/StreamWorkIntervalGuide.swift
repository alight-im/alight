import DocKit

/// Conceptual guide to the native device-stream and work-interval syscall
/// machinery, especially ownership across asynchronous completions.
@DocPage(title: "Tarwin streams and work intervals", path: "tarwin/syscall/streams-work-intervals")
enum StreamWorkIntervalGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Device streams and work intervals are both ownership protocols disguised as small system calls. A stream moves the ownership of fixed ring slots between a client and the Devices service; a work interval moves accounting authority between user execution and the scheduler. The syscall layer's correctness therefore comes from exact state transitions, not from the size of the wire records. Every operation either completes the transition once or leaves every object, slot, reservation and accounting token exactly where the caller can still reason about it.
        """#)

        DocText("Stream shape and service authority").docHeading(1).tocID("stream-shape")

        DocText(#"""
        The public stream calls are deliberately thin at the kernel boundary. `Device.list`, `Stream.open`, `Stream.enqueue`, `Stream.start`, `Stream.stop`, `Stream.flush`, `Stream.reconfigure` and `Stream.control` are routed to the Devices service because hardware state, privacy policy, format negotiation and class-specific controls are service authority. The kernel provider still validates arity, handle types, exact rights, user-buffer containment and the Appendix A.3 argument tail before any payload byte is copied. `Stream.buffer` is different: it is synchronous because the ring slot's Memory object is part of the stream's kernel-visible composition and the caller needs a handle it can map immediately.
        """#)

        DocText(#"""
        The service-side private bank is the other half of the same protocol. `Stream.create` gives the kernel a descriptor and an array of DeviceShareable Memory objects; `Stream.next` takes the oldest client-owned slot; `Stream.complete` returns it with a packet; `Stream.lost` publishes a device-side continuity gap; and `Stream.configure` replaces the ring while stopped. The service never receives access to the client address space and never invents a slot index. Ownership is expressed entirely in the slot table the kernel maintains.
        """#)

        DocText("Slot ownership").docHeading(1).tocID("slot-ownership")

        DocText(#"""
        Each slot has exactly one owner: client, device or in-flight completion. `Stream.enqueue` proves that the slot is client-owned before moving it to the device. `Stream.next` moves only device-owned work into the service's active operation. `Stream.complete` returns precisely that slot to the client completion stream with the actual timestamp, valid length, flags and status supplied by the device. A completion error such as Underrun or Overrun still returns the slot; losing the buffer because the data was late would make recovery impossible and would violate the model that buffer ownership and data quality are separate facts.
        """#)

        DocText(#"""
        Stop is cancellation of ownership, not destruction of evidence. Every slot still with the device returns with Cancelled and unanswered client operations finish rather than being silently dropped. Flush is output-stream completion of previously accepted work: it cannot be reinterpreted as a queue drain that throws data away. Reconfiguration is valid only while stopped because replacing the Memory ring while a device or completion owns a slot would make the same physical buffer have two owners. The implementation's state machine is therefore the security boundary; convenience wrappers above it must not weaken those preconditions.
        """#)

        DocText(#"""
        Device restart is a first-class transition. A device end can be closed and replaced while the client end survives. Enqueued slots that the old device owned are returned before new work is accepted, and the client can observe discontinuity without losing ring geometry. The kernel does not guess whether a device reset means data loss: the service reports the gap with `Stream.lost`, while input and output directions interpret that gap according to the stream semantics. Underrun on output and overrun or discontinuity on input are visible completion details rather than hidden counters alone.
        """#)

        DocText("Copying and completion discipline").docHeading(1).tocID("stream-copying")

        DocText(#"""
        Descriptors and packets travel by bounded user-memory copies. The 96-byte descriptor and 32-byte packet have fixed wire sizes; control buffers are variable but are copied through fault-recoverable user accessors only after authority has been proved. `Stream.control` is the widest call in the surface and exercises the Appendix A.3 tail path. The provider validates the wire, while the service decides whether a class-specific request is supported. This separation prevents the kernel from growing an ioctl-like policy interpreter.
        """#)

        DocText(#"""
        Completions are reservations with exact ownership. If a port cannot accept the completion, submission fails before the state transition, or an already accepted operation is completed by a defined terminal path. A completion is never made optional because the queue is inconveniently full. Cancellation, peer close and device loss race with ordinary completion, but the operation has one winner: exactly one completion result, and every handle or slot reference accounted for in that outcome.
        """#)

        DocText("Work intervals").docHeading(1).tocID("work-intervals")

        DocText(#"""
        A work interval is a bounded execution interval whose CPU cost is attributed to the job and whose completion can boost the threads that were waiting for it. Creation and joining establish the scheduler-visible object. `begin` marks the calling thread as doing the work and `complete` ends the interval, charges the elapsed execution and applies the boost ownership transfer once. This is not a timer convenience API: it is part of Tarwin's scheduling-accuracy model, alongside admission control and QoS ceilings.
        """#)

        DocText(#"""
        The implementation uses fixed slab storage because kernel work-interval state must not scale with hostile user input beyond explicit resource policy. Leaving an interval detaches the caller without rewriting history. Completion after cancellation, process exit or peer teardown must still be idempotent in ownership terms: scheduler charge is applied to the interval that did the work, a boost token is consumed at most once, and no completed interval continues to pin a thread or job merely because user mode failed to close a handle promptly.
        """#)

        DocText(#"""
        The scheduler boundary remains narrow. The syscall module reports interval begin, end and completion evidence; it does not implement run-queue policy inline. A realtime or QoS decision still belongs to the scheduler composition. That separation is what lets the same wire semantics survive different machine scheduling implementations while preserving exact accounting and boost ownership.
        """#)

        DocText("Scale posture").docHeading(1).tocID("scale")

        DocText(#"""
        Stream scale is measured by slot roundtrips across small and large rings, repeated device loss and restart, full-port refusal, cancellation and reconfiguration. The required property is not merely throughput: lookup and slot transitions must stay indexed by ring geometry, not scan unrelated objects, and failure paths must not allocate cleanup state proportional to the number of in-flight operations. Work-interval scale is measured by repeated begin/complete cycles and many independent intervals so charging does not become a scan of all threads or jobs.
        """#)

        DocText(#"""
        Host tests exercise behavior and ownership because tunable constants alone prove nothing. They cover slot ownership order, stop cancellation, flush completion, gaps, underrun and overrun reporting, driver restart replay, close behavior, reconfiguration, forwarded service calls, synchronous buffer-handle installation, latency information and large-ring operation. Work-interval tests cover create/join/leave/begin/complete behavior and scheduler charge and boost evidence. Kernel-profile checking compiles both kernel modules as freestanding Embedded Swift on the reference architectures and enforces the invariant comments on unsafe accesses.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition")

        DocText(#"""
        The remaining composition responsibility is wiring, not semantic invention. A production kernel must connect the stream forwarding boundary to the Devices service, supply Io ports with bounded completion capacity, provide DeviceShareable Memory validation and route scheduler work-interval events into the real run queue. A composition that skips those adapters does not have partial stream or interval support with different semantics; it has no user-visible support, because the exact behavior defined here is part of the ABI.
        """#)
    }
}
