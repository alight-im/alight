import DocKit

/// How block quality of service crosses the scheduler boundary and how the
/// block package uses kernel IPC objects without turning port machinery into
/// storage policy.
@DocPage(title: "Tarwin block QoS and kernel ports", path: "tarwin/block/qos-kernel-ports")
enum TarwinBlockQosKernelPorts {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Block quality of service has two representations. The wire uses operation classes because every request must carry the issuer's intent across address spaces. The kernel scheduler uses its internal execution classes because preemption and inheritance belong to CPU scheduling. Block QoS composition translates between them exactly once, at the boundary where a request is admitted.
        """#)

        DocText("Class translation").docHeading(1).tocID("classes")

        DocText(#"""
        `UserInteractive` and `UserInitiated` requests bypass queued `Utility` and `Background` work. `Standard` sits between those bands. The ordering is urgency, not privilege: a background operation already issued to the device may finish, but a queued lower-class operation must not keep new foreground work waiting behind an arbitrary train of bulk I/O. Background I/O receives a share of device bandwidth rather than starvation. That share rises while the device is idle and falls when foreground work is pending.
        """#)

        DocText(#"""
        Process ceilings are fixed-capacity evidence rather than a global scan. The kernel QoS surface keeps process membership and terminal state in caller-pinned hash slots. A terminating process keeps that fact sticky so a late child or restarted identifier cannot silently escape enforcement. This matters to block storage because an attacker or runaway process must not convert storage QoS into a memory or lookup amplification primitive.
        """#)

        DocText("Port-backed completion").docHeading(1).tocID("ports")

        DocText(#"""
        `PortBlockQueue` preserves the scheduler's ordering and restart semantics while delivering completions through Tarwin IPC ports. Completion-port reservation is exact: a scheduler operation cannot be accepted merely because a port appears to exist, and a terminal operation cannot be released while a stale ring copy could still resurrect it. Cancellation drains the reserved completion slot rather than fabricating a successful device completion.
        """#)

        DocText(#"""
        `TarwinBlockKernel` provides the production kernel object-space implementation of the port protocol. It retains the exact port objects used by the scheduler and indexes them in fixed storage. It does not reinterpret them as file descriptors, capabilities or request identifiers. Object identity remains the kernel object's identity; scheduler identity remains the operation identifier and epoch pair. Keeping those namespaces separate is what makes exact completion validation possible.
        """#)

        DocText("Hardware-queue ring pairs").docHeading(1).tocID("ring-pairs")

        DocText(#"""
        `BlockKernelRingPair` binds one hardware queue number to the request-producer and completion-consumer endpoints constructed from the same `IoRingMapping`. That construction is the storage attachment contract. Once the pair exists, publication and completion interpretation always use the queue number carried by the pair rather than relying on every call site to pass a matching endpoint argument.
        """#)

        DocText(#"""
        Both directions are bounded drains. Publication stops at the caller's budget, at scheduler idle, at ring capacity or on exact endpoint evidence without losing the ready operation. Completion consumption treats malformed, stale, forged and duplicate driver records as hostile input: each record is consumed exactly once so it cannot act as permanent backpressure, but only a record naming the current queue, epoch and live operation retires storage work. The per-record cost does not scan other hardware queues or the live-operation slab.
        """#)

        DocText(#"""
        `BlockKernelRingSet` is the fixed multi-queue attachment above those pairs. It owns only persistent round-robin lane cursors over caller-pinned pair storage, never copies ring endpoints and never stores operation history. Each publication or completion turn has three explicit bounds: how many hardware lanes may be visited, how many records one lane may transfer and how many records the whole turn may transfer. A lane with a full ring, no ready operation or an unresolved DMA payload does not starve the other lanes. Cursor corruption or wrong-side endpoint evidence stops the turn with the exact lane because that driver instance's shared memory can no longer be interpreted safely.
        """#)

        DocText("Registered device composition").docHeading(1).tocID("device-composition")

        DocText(#"""
        `BlockKernelPortDevice` is the composition those pieces exist for. It is one move-only kernel attachment whose constructor consults the authenticated control directory, derives the port-backed scheduler from the registered media limits and queue geometry and requires one position-bound ring pair per registered hardware queue. There is no constructor path that copies geometry through an unauthenticated caller or attaches rings to a device the control plane never admitted. Client admission likewise has one path: `BlockQosSubmission.stamped` chooses the enforced class, reserves the completion operation and enters exactly that operation as one step.
        """#)

        DocText(#"""
        Recovery and removal are ordering surfaces rather than loose calls composed correctly by convention. Replacement first requires the control directory to name a different driver instance with unchanged registered geometry. Fresh replacement rings are then validated against that geometry. Publication stops, the old backend supplies exact drain evidence, recovery advances the operation epoch and only then the ring attachment changes. A backend that cannot drain leaves the stopped old attachment retryable instead of half-replaced. Removal repeats the drain-first rule, proves the control entry still carries this attachment's unchanged registered shape, and erases the control identity only after all live operations have become terminal. The serving control driver may already be the admitted replacement: removal is the escalation path when replacement cannot complete, because the data plane still owns the old backend's drain. A re-registered shape is never stolen by a stale attachment; client completion authority and block-device discoverability end in the same order as data-path truth.
        """#)

        DocText("Wakeup and event routing").docHeading(1).tocID("wakeups")

        DocText(#"""
        The kernel-port call machine routes object readiness, port waits and probe events. Its tests cover the wake path because a correct storage state machine is useless if the thread that owns restart or completion cannot be woken. Event routing is observational evidence only. A probe event may report acceptance, completion, restart or removal, but it never authorizes the underlying operation and never replaces exact ring validation.
        """#)

        DocText("Boundary rules").docHeading(1).tocID("boundaries")

        DocText(#"""
        Nothing in the portable block package imports K frameworks. Kernel integration is a separate package that implements the small port surface against kernel objects. Conversely, the kernel port implementation does not contain media policy: it does not decide whether a write overlaps a zone, whether an atomic unit is aligned or whether background bandwidth should rise. Those are block-layer decisions tested independently of kernel object plumbing.
        """#)

        DocText(#"""
        This boundary keeps both sides honest. The portable scheduler can be tested at scale on a host without pretending the host test is a kernel boot. The kernel composition can be embedded-checked without hiding scheduling policy behind object-system callbacks. Parity comes from using the same wire records and scheduler state machines in both places.
        """#)
    }
}
