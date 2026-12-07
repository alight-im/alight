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

        DocText("Operation-handle cancellation").docHeading(1).tocID("cancellation")

        DocText(#"""
        Cancellation crosses two lock domains. A completion-port cancellation callback runs beneath the port lock and names the exact generation-checked port operation. The block scheduler is serialized outside that lock; entering it from the callback would invert the order used at submission, where scheduler state is entered before the port reservation. `BlockKernelCancellationQueue` is therefore the block device's fixed ingress boundary. The machine callback copies only the port identity, source object and whole operation token into one pinned FIFO slot. It does not scan the scheduler, finish a completion or reinterpret the operation. `BlockKernelCancellationRouter` resolves the source object through fixed hash storage before that copy, because the completion kind is ABI evidence rather than authority that an operation belongs to block storage. `BlockKernelPortCallMachine.cancelBlockOperation` is the production ownership branch: a routed report never reaches the ordinary machine, an owned report refused by ingress remains fail-closed block evidence rather than falling through to another asynchronous backend, and only an unowned source or foreign completion kind returns `.unrouted` so the outer machine performs ordinary cancellation delivery and asynchronous-call wake handling in one place. The object passed to mediated submission is therefore both the completion-ordering identity and the cancellation-routing identity; composition registers every such object before exposing it. Unknown sources fail closed and never enter a device queue.
        """#)

        DocText(#"""
        The device owner settles copied reports later under its normal serialization. Settlement validates the whole token and attachment against the live reservation, so a report about an operation that already completed is consumed once as stale evidence and can never cancel the operation that reused the underlying scheduler index. A pending cancelled operation becomes terminal before publication; an issued operation remains media truth until the backend completes it or restart/removal recovery drains it. Release still waits for buffer retirement before publishing the port's cancellation error.
        """#)

        DocText(#"""
        Capacity is part of the correctness rule. One production cancellation queue is attached to one device and has at least one report slot for every pending-operation slot. A live port reservation is reported for cancellation at most once, but a copied report can outlive the operation it names; the device therefore amortizes one settlement into every admission and spends part of every request-publication budget on ingress. Ordinary churn cannot then become an unbounded stale-report backlog. Refusal of an undersized queue at device construction prevents a half-wired composition, while duplicate, misrouted or unserviced reports fail closed and leave sticky overflow evidence. Publication settlement happens before exposing new work to the driver, so a cancellation already copied by the machine cannot be overtaken merely because the port-lock callback could not enter the scheduler.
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

        DocText("Multi-driver control fanout").docHeading(1).tocID("control-fanout")

        DocText(#"""
        Control rings have the opposite independence boundary from hardware data lanes. The lanes in one `BlockKernelRingSet` belong to one driver instance, so corrupt shared memory stops that instance's turn. Control connections in `BlockKernelControlFanout` belong to different authenticated driver instances. The fanout therefore treats terminal endpoint evidence as a conviction of only the connection that produced it: exact device and driver fault evidence is emitted before that connection is detached and the round-robin turn continues into the independent drivers behind it. This prevents one malformed hot-plug driver from becoming a permanent control-plane denial-of-service lane while preserving exact per-driver evidence for replacement or removal escalation.
        """#)

        DocText(#"""
        Fanout storage follows the same fixed-capacity rule as the rest of the kernel surface. Driver-instance lookup is a hash operation over caller-pinned slots, live connections form their own chain so empty boot capacity is never scanned, and parallel noncopyable ring storage is initialized or deinitialized exactly at attach and detach. Control events and producer notifications carry device and driver identity because the fanout cannot use a single bound session's implicit identity. Registration admissions are counted incrementally as connections cross into the registered state; no drain scans the fanout to rediscover control truth already admitted into `BlockDeviceControl`.
        """#)

        DocText("Registered device composition").docHeading(1).tocID("device-composition")

        DocText(#"""
        `BlockKernelPortDevice` is the composition those pieces exist for. It is one move-only kernel attachment whose constructor consults the authenticated control directory, derives the port-backed scheduler from the registered media limits and queue geometry and requires one position-bound ring pair per registered hardware queue. There is no constructor path that copies geometry through an unauthenticated caller or attaches rings to a device the control plane never admitted. Client admission likewise has one path: `BlockQosSubmission.stamped` chooses the enforced class, reserves the completion operation and enters exactly that operation as one step.
        """#)

        DocText(#"""
        Recovery and removal are ordering surfaces rather than loose calls composed correctly by convention. Replacement first requires the control directory to name a different driver instance with unchanged registered geometry. Fresh replacement rings are then validated against that geometry. Publication stops, the old backend supplies exact drain evidence, recovery advances the operation epoch and only then the ring attachment changes. A backend that cannot drain leaves the stopped old attachment retryable instead of half-replaced. Removal repeats the drain-first rule, proves the control entry still carries this attachment's unchanged registered shape, and erases the control identity only after all live operations have become terminal. The serving control driver may already be the admitted replacement: removal is the escalation path when replacement cannot complete, because the data plane still owns the old backend's drain. A re-registered shape is never stolen by a stale attachment; client completion authority and block-device discoverability end in the same order as data-path truth. The composition evidence deliberately includes the production fixed process-ceiling projection and the production synchronous and asynchronous driver services on the opposite side of the same real IPC rings, so authenticated class stamping and the kernel scheduler's epoch transition are tested against the same admission-stop and replacement ordering actual storage driver owners use rather than against records scripted by the test. The asynchronous composition is the decisive hardware case: accepted media remains exact token occupancy across `beginDrain`, replacement waits for that occupancy to reach zero, an old completion the kernel accepted retires normally, and an operation whose completion never reached kernel acceptance is replayed under the new epoch rather than inferred complete from backend drain.
        """#)

        DocText(#"""
        `BlockKernelDeviceSet` is the fixed multi-device data-plane fanout above that composition. It is not a device registry of convenience: attachment requires an existing authenticated control registration, parallel pinned device storage is initialized only for live attachments, and callers receive a generation-checked `(device, incarnation)` handle. Hot-plug detach can reuse the underlying slot only with a new incarnation, so a stale client, restart worker or removal path cannot route work, completions or terminal release into a newer device that happens to use the same stable identity. Serving attachments form a round-robin chain over their own live links rather than scanning empty fixed capacity. Each fanout turn carries four independent bounds: how many devices may be visited, how many hardware lanes one device may visit, how many records one lane may transfer and how many operations the whole turn may transfer. Endpoint corruption convicts and quarantines only the device whose shared memory produced it; independent devices behind it continue in the same bounded turn. Restart returns that exact incarnation to service only after the per-device control and drain ordering succeeds. Removal is likewise an object-lifecycle boundary rather than disappearance from a table: the attachment leaves the serving chain immediately, but its generation remains live while terminal operations still hold DMA pins or completion-port credit. Terminal-bearing attachments therefore form a second intrusive chain independent of service eligibility. The multi-device terminal drain walks that chain in persistent round-robin order, charges at most one terminal operation to a device before moving on and passes the exact generation and operation identity to buffer retirement. A failed retirement remains oldest inside its own device without monopolizing the fanout or starving independent media, and removal from the serving chain cannot hide its terminal work. `detach` is refused until those operations have been released, after which the parallel noncopyable device storage is deinitialized and the slot becomes reusable.
        """#)

        DocText("Wakeup and event routing").docHeading(1).tocID("wakeups")

        DocText(#"""
        The kernel-port call machine routes object readiness, port waits and probe events. Its tests cover the wake path because a correct storage state machine is useless if the thread that owns restart or completion cannot be woken. Driver services mirror that distinction in the opposite direction: a completion-consumer wake uses an explicit completion-only drain whose API carries no media-start closure at all, rather than a dangerous convention that zeroed request budgets will always be copied correctly. Event routing is observational evidence only. A probe event may report acceptance, completion, restart or removal, but it never authorizes the underlying operation and never replaces exact ring validation.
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
